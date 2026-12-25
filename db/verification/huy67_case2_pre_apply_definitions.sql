-- HUY-67 Case 2 — bản sao định nghĩa TRƯỚC KHI apply 20261224_01 trên Production
-- Nguồn: Supabase project mbgiwrocfacxianindfp, captured 2026-12-24T02:27:41Z
-- Dùng để KHÔI PHỤC nếu cần (chạy bằng postgres; KHÔNG replay 0003).
-- MD5 định nghĩa (pg_get_functiondef / pg_get_viewdef):
--   sync_game(uuid,jsonb,text,text) = 6d9599c775d3bbfdefa13b79f2865e4a
--   profile_stats(...)              = 4a3efa128ad4ed696afa58c8c9aff3d1
--   v_player_games                  = 42c483aa34d5af701b8504d0282d3b4d
-- ACL trước apply:
--   sync_game / profile_stats: postgres=EXECUTE, service_role=EXECUTE (anon/authenticated bị REVOKE)
--   v_player_games: postgres=ALL, service_role=ALL (anon/authenticated không có grant)

CREATE OR REPLACE FUNCTION public.sync_game(p_game uuid, p_payload jsonb, p_match_id text DEFAULT NULL::text, p_blue_team text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      DECLARE
  g public.series_games%ROWTYPE;
  m jsonb;
  found_m jsonb;
  found_side text;
  side text;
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

    IF p_match_id IS NOT NULL THEN
      IF m->>'match_id' = p_match_id THEN
        found_m := m;
        found_side := p_blue_team;
        n := 1;
      END IF;
      CONTINUE;
    END IF;

    -- Owner chốt 21/12: cửa sổ ±30 phút.
    CONTINUE WHEN to_timestamp((m->>'start_time')::bigint)
        < g.started_at - interval '30 minutes'
      OR to_timestamp((m->>'start_time')::bigint + COALESCE((m->>'duration_sec')::int, 0))
        > COALESCE(g.confirmed_at, g.ended_at, g.started_at + interval '3 hours') + interval '30 minutes';

    FOREACH side IN ARRAY ARRAY['a', 'b']
    LOOP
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

      IF hits >= 3 AND hits > wrong THEN
        found_m := m;
        found_side := side;
        best := hits;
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
      $function$;

CREATE OR REPLACE VIEW public.v_player_games WITH (security_invoker = true) AS  WITH stats AS (
         SELECT d_1.match_id,
            d_1.uid,
            d_1.world_id,
            d_1.name,
            d_1.camp,
            d_1.win,
            d_1.result,
            d_1.hero_id,
            d_1.hero_name,
            d_1.skin_id,
            d_1.hero_level,
            d_1.player_level,
            d_1.lane,
            d_1.kill,
            d_1.death,
            d_1.assist,
            d_1.gold,
            d_1.damage_to_hero,
            d_1.damage_taken_from_hero,
            d_1.damage_to_turret,
            d_1.mvp,
            d_1.is_mvp,
            d_1.mvp_score,
            d_1.mvp_score_raw,
            d_1.badges,
            d_1.rongyu_flag,
            sum(d_1.kill) OVER t AS team_kill,
            sum(d_1.death) OVER t AS team_death,
            sum(d_1.gold) OVER t AS team_gold,
            sum(d_1.damage_to_hero) OVER t AS team_damage,
            sum(d_1.damage_taken_from_hero) OVER t AS team_taken,
            sum(d_1.damage_to_turret) OVER t AS team_turret,
            count(*) OVER t AS team_size
           FROM game_match_players d_1
          WINDOW t AS (PARTITION BY d_1.match_id, d_1.camp)
        )
 SELECT rm.user_id,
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
        CASE gp.team
            WHEN 'a'::text THEN c.team_a_id
            ELSE c.team_b_id
        END AS team_id,
    gp.team,
    g.winner,
    g.winner = gp.team AS won,
    c.sync_status,
    l.match_id,
    COALESCE(g.winner <>
        CASE m.win_camp
            WHEN 1 THEN l.blue_team
            ELSE
            CASE l.blue_team
                WHEN 'a'::text THEN 'b'::text
                ELSE 'a'::text
            END
        END, false) AS result_conflict,
        CASE d.camp
            WHEN 1 THEN 'blue'::text
            WHEN 2 THEN 'red'::text
            ELSE NULL::text
        END AS color,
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
        CASE
            WHEN d.team_size = 5 THEN d.team_kill
            ELSE NULL::bigint
        END AS team_kill,
        CASE
            WHEN d.team_size = 5 THEN d.team_death
            ELSE NULL::bigint
        END AS team_death,
        CASE
            WHEN d.team_size = 5 THEN d.team_gold
            ELSE NULL::bigint
        END AS team_gold,
        CASE
            WHEN d.team_size = 5 THEN d.team_damage
            ELSE NULL::bigint
        END AS team_damage,
        CASE
            WHEN d.team_size = 5 THEN d.team_taken
            ELSE NULL::bigint
        END AS team_taken,
        CASE
            WHEN d.team_size = 5 THEN d.team_turret
            ELSE NULL::bigint
        END AS team_turret
   FROM game_players gp
     JOIN series_games g ON g.id = gp.game_id AND g.cancelled_at IS NULL
     JOIN game_context c ON c.game_id = g.id
     JOIN room_members rm ON rm.id = gp.member_id
     LEFT JOIN game_match_links l ON l.game_id = g.id
     LEFT JOIN game_matches m ON m.match_id = l.match_id
     LEFT JOIN stats d ON d.match_id = l.match_id AND d.uid = gp.game_uid AND NOT d.world_id IS DISTINCT FROM gp.world_id AND gp.team =
        CASE d.camp
            WHEN 1 THEN l.blue_team
            ELSE
            CASE l.blue_team
                WHEN 'a'::text THEN 'b'::text
                ELSE 'a'::text
            END
        END
  WHERE rm.user_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.profile_stats(p_user uuid, p_modes text[] DEFAULT NULL::text[], p_from timestamp with time zone DEFAULT NULL::timestamp with time zone, p_to timestamp with time zone DEFAULT NULL::timestamp with time zone, p_hero integer DEFAULT NULL::integer, p_lane integer DEFAULT NULL::integer, p_last integer DEFAULT NULL::integer, p_community uuid DEFAULT NULL::uuid, p_team uuid DEFAULT NULL::uuid, p_tournament uuid DEFAULT NULL::uuid, p_bo integer DEFAULT NULL::integer, p_color text DEFAULT NULL::text, p_won boolean DEFAULT NULL::boolean, p_mvp boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
        WITH f AS (
          SELECT *
          FROM public.v_player_games
          WHERE user_id = p_user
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
      $function$;

-- Khôi phục ACL đúng như trước apply
REVOKE ALL ON FUNCTION public.sync_game(uuid,jsonb,text,text) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sync_game(uuid,jsonb,text,text) TO service_role;
REVOKE ALL ON FUNCTION public.profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public.profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean) TO service_role;
REVOKE ALL ON public.v_player_games FROM anon, authenticated;
GRANT ALL ON public.v_player_games TO service_role;
