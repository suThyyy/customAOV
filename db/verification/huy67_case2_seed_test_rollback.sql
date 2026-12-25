-- HUY-67 Case 2 seed/test (TRANSACTION ONLY, ends with ROLLBACK, NO COMMIT)
-- Chạy sau migration 20261224_01_game_match_history_case2.sql.
-- Phủ: ±10'/ngoài ±10' (bỏ ±30'), hits=1, hits>=2 & wrong>=2, win sai Host,
-- nhiều trận hợp lệ -> needs_review, UID sai đội không cộng stats (v_player_games + profile_stats),
-- khai Hero/Lane một phần (assignments rỗng) vẫn đi Case 2, idempotency.
-- Dùng 10 user_id có sẵn trong prod auth.users (giống HUY-65 seed), mọi thay đổi bị ROLLBACK.
BEGIN;
SET LOCAL lock_timeout = '5s';

DROP TABLE IF EXISTS pg_temp.huy67_results;
CREATE TEMP TABLE huy67_results(step text, ok boolean, detail jsonb) ON COMMIT DROP;

CREATE OR REPLACE FUNCTION pg_temp.mk_player(
  p_uid text, p_camp int, p_win boolean, p_hero int, p_lane int, p_kill int
) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'uid', p_uid, 'world_id', 9999, 'name', 'P-' || p_uid,
    'camp', p_camp, 'win', p_win,
    'hero_id', p_hero, 'lane', p_lane,
    'kill', p_kill, 'death', 1, 'assist', 2,
    'gold', 10000, 'damage_to_hero', 30000,
    'damage_taken_from_hero', 15000, 'damage_to_turret', 3000,
    'mvp_score', 7.5, 'is_mvp', false
  );
$$;

-- 5 slot xanh (camp 1) + 5 slot đỏ (camp 2); phần tử NULL/trống được lấp bằng UID lạ.
CREATE OR REPLACE FUNCTION pg_temp.mk_match(
  p_match_id text, p_start_epoch bigint, p_win_camp int,
  p_blue text[], p_red text[]
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  blue jsonb[] := '{}';
  red jsonb[] := '{}';
  i int;
  uid text;
BEGIN
  FOR i IN 1..5 LOOP
    uid := COALESCE(p_blue[i], '888000000' || i::text);
    blue := blue || pg_temp.mk_player(uid, 1, p_win_camp = 1, 100 + i, ((i - 1) % 5) + 1, 2);
    uid := COALESCE(p_red[i], '888001000' || i::text);
    red := red || pg_temp.mk_player(uid, 2, p_win_camp = 2, 110 + i, ((i - 1) % 5) + 1, 1);
  END LOOP;
  RETURN jsonb_build_object(
    'match_id', p_match_id,
    'game_type', 6,
    'game_type_name', 'Đấu Tùy Chọn 5v5',
    'start_time', p_start_epoch,
    'duration_sec', 900,
    'win_camp', p_win_camp,
    'is_bot_match', false,
    'is_ai_mode', false,
    'is_warm_battle', false,
    'player_count', 10,
    'team_blue', to_jsonb(blue),
    'team_red', to_jsonb(red)
  );
END;
$$;

DO $$
DECLARE
  v_host uuid := '1cba6ba1-7528-46ba-ae2e-9541b804013d';
  v_room uuid := 'a0670000-0000-0000-0000-000000000001';
  v_series uuid := 'a0670000-0000-0000-0000-000000000002';
  v_users uuid[] := ARRAY[
    'c9e3bc61-37cd-46b9-8d5a-826714926204',
    '708b6a82-ef38-4321-b925-d38afced35f8',
    '5eed0000-0000-4000-8000-000000000001',
    '5eed0000-0000-4000-8000-000000000002',
    '5eed0000-0000-4000-8000-000000000003',
    '5eed0000-0000-4000-8000-000000000004',
    '5eed0000-0000-4000-8000-000000000005',
    '5eed0000-0000-4000-8000-000000000006',
    '5eed0000-0000-4000-8000-000000000007',
    '5eed0000-0000-4000-8000-000000000008'
  ]::uuid[];
  v_uids text[] := ARRAY[
    '7770000001','7770000002','7770000003','7770000004','7770000005',
    '7770000006','7770000007','7770000008','7770000009','7770000010'
  ];
  v_blue_uids text[] := v_uids[1:5];
  v_red_uids text[] := v_uids[6:10];
  v_member_ids uuid[] := ARRAY[
    'a0670000-0000-0000-0000-000000000101',
    'a0670000-0000-0000-0000-000000000102',
    'a0670000-0000-0000-0000-000000000103',
    'a0670000-0000-0000-0000-000000000104',
    'a0670000-0000-0000-0000-000000000105',
    'a0670000-0000-0000-0000-000000000106',
    'a0670000-0000-0000-0000-000000000107',
    'a0670000-0000-0000-0000-000000000108',
    'a0670000-0000-0000-0000-000000000109',
    'a0670000-0000-0000-0000-000000000110'
  ]::uuid[];
  v_base_start timestamptz := date_trunc('second', now()) - interval '30 seconds';
  -- Mỗi ván bắt đầu ở v_base_start + game_no phút; epoch đối chiếu phải tính theo started_at của chính ván đó.
  g_in10 uuid := 'a0670000-0000-0000-0000-000000000201';
  g_out_plus uuid := 'a0670000-0000-0000-0000-000000000202';
  g_out_minus uuid := 'a0670000-0000-0000-0000-000000000203';
  g_out30 uuid := 'a0670000-0000-0000-0000-000000000204';
  g_hits1 uuid := 'a0670000-0000-0000-0000-000000000205';
  g_wrong uuid := 'a0670000-0000-0000-0000-000000000206';
  g_badwin uuid := 'a0670000-0000-0000-0000-000000000207';
  g_multi uuid := 'a0670000-0000-0000-0000-000000000208';
  g_wrongcamp uuid := 'a0670000-0000-0000-0000-000000000209';
  i int;
  v_payload jsonb;
  v_status text;
  v_link_count int;
  v_import_count int;
  v_ctx_status text;
  v_ctx_hits int;
  v_user_stats jsonb;
  v_row record;
BEGIN
  -- 1) Seed 10 profiles (tất cả world 9999, UID mới) — ROLLBACK ở cuối.
  FOR i IN 1..10 LOOP
    UPDATE public.game_profiles
    SET game_uid = v_uids[i], world_id = 9999
    WHERE user_id = v_users[i];
  END LOOP;

  INSERT INTO huy67_results(step, ok, detail)
  SELECT 'seed_profiles', count(*) = 10, jsonb_build_object('linked', count(*))
  FROM public.game_profiles
  WHERE user_id = ANY(v_users) AND game_uid = ANY(v_uids) AND world_id = 9999;

  INSERT INTO public.rooms (id, host_user_id, invite_code, status, room_name, best_of, visibility, play_style, allocation_mode, room_mode)
  VALUES (v_room, v_host, 'huy67-case2-seed-rollback', 'open', 'HUY67 Case2 seed', 3, 'private', 'fun', 'random', NULL);

  INSERT INTO public.room_series (id, room_id, round_no, best_of, rules_version)
  VALUES (v_series, v_room, 1, 3, 1);

  FOR i IN 1..10 LOOP
    INSERT INTO public.room_members (id, room_id, user_id, member_kind, display_name, status)
    VALUES (v_member_ids[i], v_room, v_users[i], 'account', 'P' || i::text, 'active');
    INSERT INTO public.series_players (series_id, member_id, display_name, slot, team)
    VALUES (v_series, v_member_ids[i], 'P' || i::text, i, CASE WHEN i <= 5 THEN 'a' ELSE 'b' END);
  END LOOP;

  -- 9 ván độc lập, assignments rỗng (khai Hero/Lane một phần / không khai -> Case 2).
  FOR i IN 1..9 LOOP
    -- Prod có partial unique index series_one_started_unconfirmed_game (series_id) WHERE ended_at IS NULL;
    -- set sẵn ended_at/confirmed_at để 9 ván cùng series hợp lệ. Case 2 sync_game chỉ dùng started_at + winner.
    INSERT INTO public.series_games (id, series_id, game_no, started_at, ended_at, confirmed_at, confirmed_by, winner, assignments)
    VALUES (
      CASE i
        WHEN 1 THEN g_in10 WHEN 2 THEN g_out_plus WHEN 3 THEN g_out_minus
        WHEN 4 THEN g_out30 WHEN 5 THEN g_hits1 WHEN 6 THEN g_wrong
        WHEN 7 THEN g_badwin WHEN 8 THEN g_multi ELSE g_wrongcamp
      END,
      v_series, i,
      v_base_start + (i || ' minutes')::interval,
      v_base_start + (i || ' minutes')::interval + interval '15 minutes',
      v_base_start + (i || ' minutes')::interval + interval '15 minutes',
      v_host, 'a', '[]'::jsonb
    );
  END LOOP;

  INSERT INTO huy67_results(step, ok, detail)
  SELECT 'seed_games', count(DISTINCT sg.id) = 9 AND count(*) FILTER (WHERE gp.game_uid IS NOT NULL) = 90,
    jsonb_build_object('games', count(DISTINCT sg.id), 'game_players', count(*) FILTER (WHERE gp.game_uid IS NOT NULL))
  FROM public.game_players gp JOIN public.series_games sg ON sg.id = gp.game_id
  WHERE sg.series_id = v_series;

  -- (1) Trong ±10' (+9'), hits=2, wrong=0, win khớp Host('a') -> matched (Case 2, assignments=[]).
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-IN10', extract(epoch from v_base_start + interval '1 minute')::bigint + 9 * 60, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_in10, v_payload);
  SELECT count(*) INTO v_link_count FROM public.game_match_links WHERE game_id = g_in10;
  SELECT sync_status, uid_hits INTO v_ctx_status, v_ctx_hits FROM public.game_context WHERE game_id = g_in10;
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('1_within_10min_hits2_matched',
    v_status = 'matched' AND v_ctx_status = 'matched' AND v_ctx_hits = 7 AND v_link_count = 1,
    jsonb_build_object('status', v_status, 'uid_hits', v_ctx_hits, 'links', v_link_count));

  -- (2) Idempotency: gọi lại -> matched, không thêm link/trận.
  v_status := public.sync_game(g_in10, v_payload);
  SELECT count(*) INTO v_link_count FROM public.game_match_links WHERE game_id = g_in10;
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('2_idempotent', v_status = 'matched' AND v_link_count = 1,
    jsonb_build_object('status', v_status, 'links', v_link_count));

  -- (3) Ngoài ±10' phía +11' -> not_found.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-OUT-PLUS11', extract(epoch from v_base_start + interval '2 minutes')::bigint + 11 * 60, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_out_plus, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('3_outside_10min_plus11_not_found', v_status = 'not_found',
    jsonb_build_object('status', v_status));

  -- (4) Ngoài ±10' phía -11' -> not_found.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-OUT-MINUS11', extract(epoch from v_base_start + interval '3 minutes')::bigint - 11 * 60, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_out_minus, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('4_outside_10min_minus11_not_found', v_status = 'not_found',
    jsonb_build_object('status', v_status));

  -- (5) Ngoài ±10' nhưng vẫn nằm trong ±30' cũ (+25') -> not_found (bỏ ±30').
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-OUT-OLD30', extract(epoch from v_base_start + interval '4 minutes')::bigint + 25 * 60, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_out30, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('5_old_30min_window_removed', v_status = 'not_found',
    jsonb_build_object('status', v_status));

  -- (6) hits = 1 -> not_found.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-HITS1', extract(epoch from v_base_start + interval '5 minutes')::bigint, 1,
      ARRAY[v_uids[1], NULL, NULL, NULL, NULL], ARRAY[NULL, NULL, NULL, NULL, NULL])
  ));
  v_status := public.sync_game(g_hits1, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('6_hits1_not_found', v_status = 'not_found', jsonb_build_object('status', v_status));

  -- (7) hits = 2 nhưng wrong = 2 (2 UID phe 'a' lạc sang camp 2) -> not_found.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-WRONG', extract(epoch from v_base_start + interval '6 minutes')::bigint, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL],
      ARRAY[v_uids[3], v_uids[4], NULL, NULL, NULL])
  ));
  v_status := public.sync_game(g_wrong, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('7_hits_not_gt_wrong_not_found', v_status = 'not_found', jsonb_build_object('status', v_status));

  -- (8) hits = 2, wrong = 0 nhưng win_camp=2 (phe đỏ thắng, Host khai 'a') -> not_found.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-BADWIN', extract(epoch from v_base_start + interval '7 minutes')::bigint, 2,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_badwin, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('8_winner_mismatch_not_found', v_status = 'not_found', jsonb_build_object('status', v_status));

  -- (9) Hai trận cùng hợp lệ trong payload -> needs_review, không link/import.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-MULTI-1', extract(epoch from v_base_start + interval '8 minutes')::bigint, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids),
    pg_temp.mk_match('HUY67-M-MULTI-2', extract(epoch from v_base_start + interval '8 minutes')::bigint + 60, 1,
      ARRAY[v_uids[1], v_uids[2], NULL, NULL, NULL], v_red_uids)
  ));
  v_status := public.sync_game(g_multi, v_payload);
  SELECT count(*) INTO v_link_count FROM public.game_match_links WHERE game_id = g_multi;
  SELECT count(*) INTO v_import_count FROM public.game_matches WHERE match_id LIKE 'HUY67-M-MULTI-%';
  SELECT sync_status INTO v_ctx_status FROM public.game_context WHERE game_id = g_multi;
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('9_multiple_valid_needs_review',
    v_status = 'needs_review' AND v_ctx_status = 'needs_review' AND v_link_count = 0 AND v_import_count = 0,
    jsonb_build_object('status', v_status, 'context_status', v_ctx_status, 'links', v_link_count, 'imported', v_import_count));

  -- (10) UID sai đội: v_uids[1] (phe 'a') xuất hiện ở camp 2 (phe 'b') trong trận hợp lệ;
  --      9 UID còn lại đúng phe -> matched; UID 1 không được cộng stats của ván này.
  v_payload := jsonb_build_object('logic_world_id', 9999, 'matches', jsonb_build_array(
    pg_temp.mk_match('HUY67-M-WRONGCAMP', extract(epoch from v_base_start + interval '9 minutes')::bigint, 1,
      ARRAY[v_uids[2], v_uids[3], v_uids[4], v_uids[5], NULL],
      ARRAY[v_uids[1], v_uids[7], v_uids[8], v_uids[9], v_uids[10]])
  ));
  v_status := public.sync_game(g_wrongcamp, v_payload);
  INSERT INTO huy67_results(step, ok, detail)
  VALUES ('10_wrong_camp_uid_still_matches_case2', v_status = 'matched',
    jsonb_build_object('status', v_status));

  INSERT INTO huy67_results(step, ok, detail)
  SELECT '11_v_player_games_wrong_camp_no_stats',
    count(*) = 10
    AND count(*) FILTER (WHERE team_match IS TRUE AND kill IS NOT NULL) = 8
    AND count(*) FILTER (WHERE team_match IS FALSE AND kill IS NULL AND member_id = v_member_ids[1]) = 1
    AND count(*) FILTER (WHERE team_match IS NULL AND kill IS NULL) = 1,
    jsonb_build_object(
      'rows', count(*),
      'correct_with_stats', count(*) FILTER (WHERE team_match IS TRUE AND kill IS NOT NULL),
      'wrong_camp_no_stats', count(*) FILTER (WHERE team_match IS FALSE AND kill IS NULL),
      'no_provider_data', count(*) FILTER (WHERE team_match IS NULL AND kill IS NULL)
    )
  FROM public.v_player_games v
  WHERE v.game_id = g_wrongcamp;

  -- Tổng 9 ván seed: uid1 đúng phe ở g_in10 (2 kill) và SAI phe ở g_wrongcamp.
  -- Nếu UID sai đội bị loại đúng: games=8 (thiếu 1 ván sai), games_with_stats=1, kills=2
  -- (trong khi UID đúng phe ở cả 2 ván khớp có games=9, games_with_stats=2, kills=4).
  INSERT INTO huy67_results(step, ok, detail)
  SELECT '12_profile_stats_wrong_camp_excluded',
    (s->>'games')::int = 8
    AND (s->>'games_with_stats')::int = 1
    AND (s->>'results')::int = 8
    AND (s->'overview'->>'kills')::int = 2,
    s
  FROM (
    SELECT public.profile_stats(
      v_users[1], NULL, v_base_start - interval '1 minute', v_base_start + interval '20 minutes',
      NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL
    ) AS s
  ) t;

  INSERT INTO huy67_results(step, ok, detail)
  SELECT '13_profile_stats_correct_uid_has_stats',
    (s->>'games')::int = 9
    AND (s->>'games_with_stats')::int = 2
    AND (s->'overview'->>'kills')::int = 4,
    s
  FROM (
    SELECT public.profile_stats(
      v_users[2], NULL, v_base_start - interval '1 minute', v_base_start + interval '20 minutes',
      NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL
    ) AS s
  ) t;

END $$;

SELECT step, ok, detail FROM huy67_results ORDER BY step;
ROLLBACK;
