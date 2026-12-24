-- HUY-67 Case 2 (Quyết định Owner 2026-12-24) — migration MỚI, KHÔNG sửa 0003
-- 0003 (20261222_01_game_match_history_v1.sql) đã apply prod ngày 2026-12-22: DO NOT REPLAY.
-- Đợt này chỉ triển khai Case 2; Case 1 (10/10 Hero ID) và 3 view giải tách issue riêng.
--
-- Thay đổi:
-- 1) sync_game: bỏ hoàn toàn cửa sổ ±30 phút, chỉ chấp nhận start_time trong ±10 phút
--    quanh series_games.started_at; Case 2 hits >= 2 VÀ hits > wrong;
--    đội thắng suy từ win_camp sau quy đổi màu phải khớp series_games.winner (Host);
--    nhiều hơn 1 trận hợp lệ -> needs_review (không import/link).
-- 2) v_player_games: thêm cột team_match (true = UID đúng phe provider, false = UID sai phe,
--    null = chưa có dữ liệu provider); chỉ join stats khi link tồn tại và camp khớp phe.
-- 3) profile_stats: loại ván có team_match = false khỏi games/results/win_rate/overview
--    => UID sai đội không được cộng stats dù nằm trong v_player_games.
--
-- Chưa apply prod. Chạy seed test db/verification/huy67_case2_seed_test_rollback.sql trước.

DO $$
BEGIN
  IF to_regclass('public.game_context') IS NULL
     OR to_regprocedure('public.sync_game(uuid,jsonb,text,text)') IS NULL
     OR to_regclass('public.game_match_players') IS NULL
  THEN
    RAISE EXCEPTION 'Apply 20261222_01_game_match_history_v1 (0003) first';
  END IF;
  IF obj_description('public.sync_game(uuid,jsonb,text,text)'::regprocedure, 'pg_proc')
     = 'HUY-67 Case 2 v2 (2026-12-24)' THEN
    RAISE EXCEPTION '20261224_01_game_match_history_case2 already applied. DO NOT REPLAY.';
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 1) sync_game — Case 2, cửa sổ ±10 phút quanh started_at
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sync_game(
  p_game uuid,
  p_payload jsonb,
  p_match_id text DEFAULT NULL,
  p_blue_team text DEFAULT NULL
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $body$
DECLARE
  g public.series_games%ROWTYPE;
  m jsonb;
  found_m jsonb;
  found_side text;
  side text;
  provider_winner text;
  n int := 0;
  hits int;
  wrong int;
  best int;
  v_status text;
BEGIN
  SELECT * INTO g FROM public.series_games WHERE id = p_game FOR UPDATE;
  IF g.id IS NULL OR g.cancelled_at IS NOT NULL THEN
    RETURN 'skipped';
  END IF;

  IF EXISTS (SELECT 1 FROM public.game_match_links WHERE game_id = p_game) THEN
    RETURN 'matched';
  END IF;

  IF (p_match_id IS NULL) <> (p_blue_team IS NULL) THEN
    RAISE EXCEPTION 'Cần cả match_id và blue_team';
  END IF;
  IF p_blue_team IS NOT NULL AND p_blue_team NOT IN ('a', 'b') THEN
    RAISE EXCEPTION 'blue_team không hợp lệ';
  END IF;

  FOR m IN SELECT * FROM jsonb_array_elements(COALESCE(p_payload->'matches', '[]'::jsonb))
  LOOP
    CONTINUE WHEN (m->>'game_type')::int IS DISTINCT FROM 6
      OR (m->>'player_count')::int <> 10
      OR COALESCE((m->>'is_bot_match')::boolean, false)
      OR COALESCE((m->>'is_ai_mode')::boolean, false)
      OR COALESCE((m->>'is_warm_battle')::boolean, false);
    CONTINUE WHEN EXISTS (
      SELECT 1 FROM public.game_match_links WHERE match_id = m->>'match_id'
    );
    CONTINUE WHEN NULLIF(m->>'start_time', '') IS NULL;

    -- Owner chốt 24/12: CHỈ ±10 phút quanh started_at, bỏ hoàn toàn ±30 phút.
    CONTINUE WHEN to_timestamp((m->>'start_time')::bigint)
        < g.started_at - interval '10 minutes'
      OR to_timestamp((m->>'start_time')::bigint)
        > g.started_at + interval '10 minutes';

    -- Ghi đè thủ công (Admin): giữ nguyên hành vi cũ, không qua rule tự ghép Case 2.
    IF p_match_id IS NOT NULL THEN
      IF m->>'match_id' = p_match_id THEN
        found_m := m;
        found_side := p_blue_team;
        n := 1;
      END IF;
      CONTINUE;
    END IF;

    CONTINUE WHEN (m->>'win_camp')::int NOT IN (1, 2)
      OR g.winner IS NULL
      OR g.winner NOT IN ('a', 'b');

    FOREACH side IN ARRAY ARRAY['a', 'b']
    LOOP
      -- win_camp=1 -> phe xanh (blue_team), win_camp=2 -> phe đỏ; phải khớp Host.
      provider_winner := CASE
        WHEN (m->>'win_camp')::int = 1 THEN side
        ELSE CASE side WHEN 'a' THEN 'b' ELSE 'a' END
      END;
      CONTINUE WHEN provider_winner IS DISTINCT FROM g.winner;

      SELECT
        count(*) FILTER (WHERE gp.team = x.team),
        count(*) FILTER (WHERE gp.team <> x.team)
      INTO hits, wrong
      FROM (
        SELECT
          p->>'uid' AS uid,
          NULLIF(p->>'world_id', '')::int AS world_id,
          CASE
            WHEN (p->>'camp')::int = 1 THEN side
            WHEN side = 'a' THEN 'b'
            ELSE 'a'
          END AS team
        FROM jsonb_array_elements(
          COALESCE(m->'team_blue', '[]'::jsonb) || COALESCE(m->'team_red', '[]'::jsonb)
        ) p
      ) x
      JOIN public.game_players gp
        ON gp.game_id = p_game
       AND gp.game_uid = x.uid
       AND gp.world_id IS NOT DISTINCT FROM x.world_id;

      -- Owner chốt 24/12 Case 2: hits >= 2 VÀ hits > wrong.
      IF hits >= 2 AND hits > wrong THEN
        found_m := m;
        found_side := side;
        best := greatest(COALESCE(best, 0), hits);
        n := n + 1;
      END IF;
    END LOOP;
  END LOOP;

  v_status := CASE
    WHEN n = 1 THEN 'matched'
    WHEN n > 1 THEN 'needs_review'
    ELSE 'not_found'
  END;

  IF n = 1 THEN
    PERFORM public.import_matches(
      jsonb_build_object(
        'logic_world_id', p_payload->'logic_world_id',
        'matches', jsonb_build_array(found_m)
      )
    );

    INSERT INTO public.game_match_links (game_id, match_id, blue_team, manual)
    VALUES (p_game, found_m->>'match_id', found_side, p_match_id IS NOT NULL)
    ON CONFLICT (game_id) DO NOTHING;

    IF NOT FOUND THEN
      v_status := 'matched';
    END IF;
  END IF;

  UPDATE public.game_context
  SET sync_status = v_status,
      uid_hits = best,
      attempts = attempts + 1,
      checked_at = now(),
      last_error = CASE WHEN v_status = 'error' THEN last_error ELSE NULL END
  WHERE game_id = p_game;

  RETURN v_status;
END;
$body$;--> statement-breakpoint

COMMENT ON FUNCTION public.sync_game(uuid, jsonb, text, text)
  IS 'HUY-67 Case 2 v2 (2026-12-24)';--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 2) v_player_games — UID sai đội KHÔNG được cộng stats
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW public.v_player_games
WITH (security_invoker = true)
AS
WITH stats AS (
  SELECT
    d.*,
    sum(d.kill) OVER t AS team_kill,
    sum(d.death) OVER t AS team_death,
    sum(d.gold) OVER t AS team_gold,
    sum(d.damage_to_hero) OVER t AS team_damage,
    sum(d.damage_taken_from_hero) OVER t AS team_taken,
    sum(d.damage_to_turret) OVER t AS team_turret,
    count(*) OVER t AS team_size
  FROM public.game_match_players d
  WINDOW t AS (PARTITION BY d.match_id, d.camp)
)
SELECT
  rm.user_id,
  gp.member_id,
  g.id AS game_id,
  g.game_no,
  g.started_at,
  c.room_id,
  c.series_id,
  c.best_of,
  c.mode,
  c.community_id,
  c.tournament_id,
  CASE gp.team WHEN 'a' THEN c.team_a_id ELSE c.team_b_id END AS team_id,
  gp.team,
  g.winner,
  (g.winner = gp.team) AS won,
  c.sync_status,
  l.match_id,
  COALESCE(
    g.winner <> CASE m.win_camp
      WHEN 1 THEN l.blue_team
      ELSE CASE l.blue_team WHEN 'a' THEN 'b' ELSE 'a' END
    END,
    false
  ) AS result_conflict,
  CASE d.camp WHEN 1 THEN 'blue' WHEN 2 THEN 'red' END AS color,
  d.hero_id,
  d.lane,
  m.duration_sec,
  d.kill,
  d.death,
  d.assist,
  d.gold,
  d.damage_to_hero,
  d.damage_taken_from_hero,
  d.damage_to_turret,
  d.mvp,
  d.is_mvp,
  d.mvp_score,
  CASE WHEN d.team_size = 5 THEN d.team_kill END AS team_kill,
  CASE WHEN d.team_size = 5 THEN d.team_death END AS team_death,
  CASE WHEN d.team_size = 5 THEN d.team_gold END AS team_gold,
  CASE WHEN d.team_size = 5 THEN d.team_damage END AS team_damage,
  CASE WHEN d.team_size = 5 THEN d.team_taken END AS team_taken,
  CASE WHEN d.team_size = 5 THEN d.team_turret END AS team_turret,
  -- true = UID khớp và đúng phe provider; false = UID khớp nhưng SAI phe (bị loại stats);
  -- null = chưa có dữ liệu provider cho ván này. Thêm ở cuối để CREATE OR REPLACE VIEW hợp lệ.
  chk.camp_ok AS team_match
FROM public.game_players gp
JOIN public.series_games g ON g.id = gp.game_id AND g.cancelled_at IS NULL
JOIN public.game_context c ON c.game_id = g.id
JOIN public.room_members rm ON rm.id = gp.member_id
LEFT JOIN public.game_match_links l ON l.game_id = g.id
LEFT JOIN public.game_matches m ON m.match_id = l.match_id
LEFT JOIN LATERAL (
  SELECT (
    gp.team = CASE p.camp
      WHEN 1 THEN l.blue_team
      ELSE CASE l.blue_team WHEN 'a' THEN 'b' ELSE 'a' END
    END
  ) AS camp_ok
  FROM public.game_match_players p
  WHERE l.match_id IS NOT NULL
    AND l.blue_team IN ('a', 'b')
    AND p.match_id = l.match_id
    AND p.uid = gp.game_uid
    AND p.world_id IS NOT DISTINCT FROM gp.world_id
) chk ON true
LEFT JOIN stats d
  ON l.match_id IS NOT NULL
 AND l.blue_team IN ('a', 'b')
 AND d.match_id = l.match_id
 AND d.uid = gp.game_uid
 AND d.world_id IS NOT DISTINCT FROM gp.world_id
 AND gp.team = CASE d.camp
   WHEN 1 THEN l.blue_team
   ELSE CASE l.blue_team WHEN 'a' THEN 'b' ELSE 'a' END
 END
WHERE rm.user_id IS NOT NULL;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 3) profile_stats — loại ván UID sai đội khỏi games/results/win_rate/overview
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.profile_stats(
  p_user uuid,
  p_modes text[] DEFAULT NULL,
  p_from timestamptz DEFAULT NULL,
  p_to timestamptz DEFAULT NULL,
  p_hero int DEFAULT NULL,
  p_lane int DEFAULT NULL,
  p_last int DEFAULT NULL,
  p_community uuid DEFAULT NULL,
  p_team uuid DEFAULT NULL,
  p_tournament uuid DEFAULT NULL,
  p_bo int DEFAULT NULL,
  p_color text DEFAULT NULL,
  p_won boolean DEFAULT NULL,
  p_mvp boolean DEFAULT NULL
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $body$
  WITH f AS (
    SELECT *
    FROM public.v_player_games
    WHERE user_id = p_user
      AND team_match IS NOT FALSE
      AND (p_modes IS NULL OR mode = ANY(p_modes))
      AND (p_from IS NULL OR started_at >= p_from)
      AND (p_to IS NULL OR started_at < p_to)
      AND (p_hero IS NULL OR hero_id = p_hero)
      AND (p_lane IS NULL OR lane = p_lane)
      AND (p_community IS NULL OR community_id = p_community)
      AND (p_team IS NULL OR team_id = p_team)
      AND (p_tournament IS NULL OR tournament_id = p_tournament)
      AND (p_bo IS NULL OR best_of = p_bo)
      AND (p_color IS NULL OR color = p_color)
      AND (p_won IS NULL OR won = p_won)
      AND (p_mvp IS NULL OR is_mvp = p_mvp)
    ORDER BY started_at DESC, game_no DESC
    LIMIT p_last
  ),
  s AS (
    SELECT *
    FROM f
    WHERE kill IS NOT NULL
      AND NOT result_conflict
  )
  SELECT jsonb_build_object(
    'games', (SELECT count(*) FROM f),
    'games_with_stats', (SELECT count(*) FROM s),
    'record_rate', (
      SELECT round(100.0 * count(*) FILTER (WHERE kill IS NOT NULL) / NULLIF(count(*), 0), 1)
      FROM f
    ),
    'win_rate', (
      SELECT round(100.0 * count(*) FILTER (WHERE won) / NULLIF(count(won), 0), 1)
      FROM f
      WHERE NOT result_conflict
    ),
    'results', (SELECT count(won) FROM f WHERE NOT result_conflict),
    'overview', (
      SELECT jsonb_build_object(
        'kills', sum(kill),
        'deaths', sum(death),
        'assists', sum(assist),
        'deathless_games', count(*) FILTER (WHERE death = 0),
        'kda', round(
          (sum(kill) + sum(assist))::numeric / CASE
            WHEN count(*) > 0 THEN greatest(1, sum(death))
          END,
          2
        ),
        'combat_join', round(
          100.0 * sum(kill + assist) FILTER (WHERE team_kill IS NOT NULL) / NULLIF(sum(team_kill), 0),
          1
        ),
        'kill_share', round(
          100.0 * sum(kill) FILTER (WHERE team_kill IS NOT NULL) / NULLIF(sum(team_kill), 0),
          1
        ),
        'death_share', round(
          100.0 * sum(death) FILTER (WHERE team_death IS NOT NULL) / NULLIF(sum(team_death), 0),
          1
        ),
        'gpm', round(
          60.0 * sum(gold) / NULLIF(sum(duration_sec) FILTER (WHERE gold IS NOT NULL), 0),
          1
        ),
        'dpm', round(
          60.0 * sum(damage_to_hero) / NULLIF(sum(duration_sec) FILTER (WHERE damage_to_hero IS NOT NULL), 0),
          1
        ),
        'taken_pm', round(
          60.0 * sum(damage_taken_from_hero) / NULLIF(sum(duration_sec) FILTER (WHERE damage_taken_from_hero IS NOT NULL), 0),
          1
        ),
        'turret_pm', round(
          60.0 * sum(damage_to_turret) / NULLIF(sum(duration_sec) FILTER (WHERE damage_to_turret IS NOT NULL), 0),
          1
        ),
        'gold_efficiency', round(
          1000.0 * sum(damage_to_hero) FILTER (WHERE gold IS NOT NULL) / NULLIF(sum(gold) FILTER (WHERE damage_to_hero IS NOT NULL), 0),
          1
        ),
        'gold_share', round(
          100.0 * sum(gold) FILTER (WHERE team_gold IS NOT NULL) / NULLIF(sum(team_gold), 0),
          1
        ),
        'damage_share', round(
          100.0 * sum(damage_to_hero) FILTER (WHERE team_damage IS NOT NULL) / NULLIF(sum(team_damage), 0),
          1
        ),
        'taken_share', round(
          100.0 * sum(damage_taken_from_hero) FILTER (WHERE team_taken IS NOT NULL) / NULLIF(sum(team_taken), 0),
          1
        ),
        'turret_share', round(
          100.0 * sum(damage_to_turret) FILTER (WHERE team_turret IS NOT NULL) / NULLIF(sum(team_turret), 0),
          1
        ),
        'avg_score', round(avg(mvp_score), 2),
        'max_score', max(mvp_score),
        'min_score', min(mvp_score),
        'win_mvp', count(*) FILTER (WHERE mvp = 'WIN_MVP'),
        'lose_mvp', count(*) FILTER (WHERE mvp = 'LOSE_MVP'),
        'avg_duration_sec', round(avg(duration_sec)),
        'heroes', count(DISTINCT hero_id),
        'top_lane', mode() WITHIN GROUP (ORDER BY lane)
      )
      FROM s
    )
  )
$body$;--> statement-breakpoint

-- Giữ nguyên ACL của 0003 (không mở quyền cho anon/authenticated).
DO $$
DECLARE
  has_anon boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon');
  has_auth boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated');
  has_service boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role');
BEGIN
  IF has_anon THEN EXECUTE 'REVOKE ALL ON FUNCTION public.sync_game(uuid,jsonb,text,text) FROM anon'; END IF;
  IF has_auth THEN EXECUTE 'REVOKE ALL ON FUNCTION public.sync_game(uuid,jsonb,text,text) FROM authenticated'; END IF;
  IF has_service THEN EXECUTE 'GRANT EXECUTE ON FUNCTION public.sync_game(uuid,jsonb,text,text) TO service_role'; END IF;
  IF has_anon THEN EXECUTE 'REVOKE ALL ON FUNCTION public.profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean) FROM anon'; END IF;
  IF has_auth THEN EXECUTE 'REVOKE ALL ON FUNCTION public.profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean) FROM authenticated'; END IF;
  IF has_service THEN EXECUTE 'GRANT EXECUTE ON FUNCTION public.profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean) TO service_role'; END IF;
  IF has_anon THEN EXECUTE 'REVOKE ALL ON public.v_player_games FROM anon'; END IF;
  IF has_auth THEN EXECUTE 'REVOKE ALL ON public.v_player_games FROM authenticated'; END IF;
  IF has_service THEN EXECUTE 'GRANT SELECT ON public.v_player_games TO service_role'; END IF;
END $$;
