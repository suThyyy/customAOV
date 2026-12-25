-- HUY-67/68 server sync job — seed/test (TRANSACTION ONLY, kết thúc ROLLBACK, NO COMMIT)
-- Chạy sau 20261224_02_match_history_sync_job.sql.
-- Phủ: pending/error, ván Host & ván BTC giải, giới hạn attempts -> exhausted,
-- cooldown, không chạy trùng (lease + advisory lock), bỏ qua unconfirmed/cancelled/linked,
-- xác thực job secret (Vault, constant-time, không trả secret), audit run, ACL.
BEGIN;
SET LOCAL lock_timeout = '5s';

CREATE TEMP TABLE huy67_sync_results(step text, ok boolean, detail jsonb) ON COMMIT DROP;

CREATE OR REPLACE FUNCTION pg_temp.expect_claim_rejected(
  p_limit int, p_cooldown interval, p_max_attempts int DEFAULT NULL
) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM public.match_history_sync_claim_batch(p_limit, p_cooldown, p_max_attempts);
  RETURN false; -- đáng lẽ phải raise exception
EXCEPTION WHEN OTHERS THEN
  RETURN true;
END $$;

CREATE OR REPLACE FUNCTION pg_temp.expect_cron_rejected(p_url text)
RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.match_history_sync_cron_register(p_url);
  RETURN false; -- đáng lẽ phải raise exception
EXCEPTION WHEN OTHERS THEN
  RETURN true;
END $$;

DO $$
DECLARE
  v_host uuid := '1cba6ba1-7528-46ba-ae2e-9541b804013d';
  v_btc uuid := '5eed0000-0000-4000-8000-000000000009';
  v_community uuid := '5eed0000-0000-4000-8001-000000000001';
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
  r record;
  i int;
  v_room uuid := 'a0680000-0000-0000-0000-000000000001';
  v_series uuid := 'a0680000-0000-0000-0000-000000000002';
  v_t_room uuid := 'a0680000-0000-0000-0000-000000000011';
  v_t_series uuid := 'a0680000-0000-0000-0000-000000000012';
  v_tournament uuid := 'a0680000-0000-0000-0000-000000000013';
  v_unconf_room uuid := 'a0680000-0000-0000-0000-000000000021';
  v_unconf_series uuid := 'a0680000-0000-0000-0000-000000000022';
  v_g_pending uuid := 'a0680000-0000-0000-0000-000000000101';
  v_g_error uuid := 'a0680000-0000-0000-0000-000000000102';
  v_g_exhausted uuid := 'a0680000-0000-0000-0000-000000000103';
  v_g_linked uuid := 'a0680000-0000-0000-0000-000000000104';
  v_g_cancelled uuid := 'a0680000-0000-0000-0000-000000000105';
  v_g_btc uuid := 'a0680000-0000-0000-0000-000000000106';
  v_g_unconfirmed uuid := 'a0680000-0000-0000-0000-000000000107';
  v_claimed uuid[];
  v_status text;
  v_attempts int;
  v_last_error text;
  v_lease_until timestamptz;
  v_run_finished timestamptz;
  v_secret text;
  v_rotated text;
BEGIN
  -- Seed: 1 phòng/series Host với 5 ván đã xác nhận (ended_at != NULL để thoả
  -- partial unique index series_one_started_unconfirmed_game trên prod).
  INSERT INTO public.rooms (id, host_user_id, invite_code, status, room_name, best_of, visibility, play_style, allocation_mode)
  VALUES (v_room, v_host, 'huy67-syncjob-host', 'open', 'SyncJob Host', 3, 'private', 'fun', 'random');
  INSERT INTO public.room_series (id, room_id, round_no, best_of, rules_version)
  VALUES (v_series, v_room, 1, 3, 1);

  INSERT INTO public.competition_tournaments (id, name, community_id, btc_id, format, scope, state)
  VALUES (v_tournament, 'HUY67 SyncJob Tournament', v_community, v_btc, 'SE', 'PUBLIC', 'DRAFT');
  -- Prod có FK competition_room_match(tournament_id, competition_node_id) -> competition_matches.
  INSERT INTO public.competition_matches (tournament_id, node_id, graph_version, best_of)
  VALUES (v_tournament, 'node-huy67-syncjob', 0, 3);
  INSERT INTO public.rooms (id, host_user_id, invite_code, status, room_name, best_of, visibility, play_style, allocation_mode, competition_tournament_id, competition_node_id)
  VALUES (v_t_room, v_host, 'huy67-syncjob-btc', 'open', 'SyncJob BTC', 3, 'private', 'fun', 'random', v_tournament, 'node-huy67-syncjob');
  INSERT INTO public.room_series (id, room_id, round_no, best_of, rules_version)
  VALUES (v_t_series, v_t_room, 1, 3, 1);

  INSERT INTO public.rooms (id, host_user_id, invite_code, status, room_name, best_of, visibility, play_style, allocation_mode)
  VALUES (v_unconf_room, v_host, 'huy67-syncjob-unconf', 'open', 'SyncJob Unconfirmed', 3, 'private', 'fun', 'random');
  INSERT INTO public.room_series (id, room_id, round_no, best_of, rules_version)
  VALUES (v_unconf_series, v_unconf_room, 1, 3, 1);

  -- Prod capture_started_legacy_game bắt buộc 10 series_players (5a/5b) cho mỗi series rules_version=1.
  FOR r IN SELECT * FROM (VALUES
    (v_room, v_series), (v_t_room, v_t_series), (v_unconf_room, v_unconf_series)
  ) AS x(room_id, series_id) LOOP
    FOR i IN 1..10 LOOP
      INSERT INTO public.room_members (id, room_id, user_id, member_kind, display_name, status)
      VALUES (gen_random_uuid(), r.room_id, v_users[i], 'account', 'P' || i::text, 'active');
    END LOOP;
    FOR i IN 1..10 LOOP
      INSERT INTO public.series_players (series_id, member_id, display_name, slot, team)
      SELECT r.series_id, rm.id, rm.display_name, i, CASE WHEN i <= 5 THEN 'a' ELSE 'b' END
      FROM public.room_members rm
      WHERE rm.room_id = r.room_id AND rm.user_id = v_users[i];
    END LOOP;
  END LOOP;

  INSERT INTO public.series_games (id, series_id, game_no, started_at, ended_at, confirmed_at, confirmed_by, winner, assignments, cancelled_at)
  VALUES
    (v_g_pending,    v_series, 1, now() - interval '10 minutes', now() - interval '8 minutes', now() - interval '8 minutes', v_host, 'a', '[]'::jsonb, NULL),
    (v_g_error,      v_series, 2, now() - interval '9 minutes',  now() - interval '7 minutes', now() - interval '7 minutes', v_host, 'b', '[]'::jsonb, NULL),
    (v_g_exhausted,  v_series, 3, now() - interval '8 minutes',  now() - interval '6 minutes', now() - interval '6 minutes', v_host, 'a', '[]'::jsonb, NULL),
    (v_g_linked,     v_series, 4, now() - interval '7 minutes',  now() - interval '5 minutes', now() - interval '5 minutes', v_host, 'a', '[]'::jsonb, NULL),
    (v_g_cancelled,  v_series, 5, now() - interval '6 minutes',  now() - interval '4 minutes', now() - interval '4 minutes', v_host, 'a', '[]'::jsonb, now()),
    (v_g_btc,        v_t_series, 1, now() - interval '5 minutes', now() - interval '3 minutes', now() - interval '3 minutes', v_btc, 'b', '[]'::jsonb, NULL);

  INSERT INTO public.series_games (id, series_id, game_no, started_at, winner, assignments)
  VALUES (v_g_unconfirmed, v_unconf_series, 1, now() - interval '4 minutes', 'a', '[]'::jsonb);

  UPDATE public.game_context SET sync_status = 'error', attempts = public.match_history_sync_max_attempts() - 1, last_error = 'timeout' WHERE game_id = v_g_error;
  UPDATE public.game_context SET sync_status = 'error', attempts = public.match_history_sync_max_attempts(), last_error = 'MAX_ATTEMPTS_EXHAUSTED: timeout' WHERE game_id = v_g_exhausted;
  UPDATE public.game_context SET sync_status = 'error', attempts = 3 WHERE game_id = v_g_linked;
  UPDATE public.game_context SET sync_status = 'pending', attempts = 0 WHERE game_id = v_g_cancelled;
  UPDATE public.game_context SET sync_status = 'error', attempts = 2, last_error = 'timeout' WHERE game_id = v_g_btc;

  INSERT INTO public.game_matches (match_id, start_time, duration_sec, win_camp)
  VALUES ('HUY67-SYNCJOB-LINKED', now() - interval '7 minutes', 900, 1);
  INSERT INTO public.game_match_links (game_id, match_id, blue_team, manual)
  VALUES (v_g_linked, 'HUY67-SYNCJOB-LINKED', 'a', false);
  UPDATE public.game_context SET sync_status = 'matched' WHERE game_id = v_g_linked;

  INSERT INTO huy67_sync_results(step, ok, detail)
  SELECT 'seed_context', count(*) = 7 AND count(*) FILTER (WHERE mode = 'tournament') = 1,
    jsonb_build_object('contexts', count(*), 'tournament', count(*) FILTER (WHERE mode = 'tournament'))
  FROM public.game_context WHERE game_id IN (v_g_pending, v_g_error, v_g_exhausted, v_g_linked, v_g_cancelled, v_g_btc, v_g_unconfirmed);

  -- (0) Chưa đặt mốc bật job => không quét ván cũ / không claim gì.
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '0 seconds');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('no_claim_before_min_confirmed_at',
    array_length(v_claimed, 1) IS NULL,
    jsonb_build_object('claimed', v_claimed));

  -- Mốc bật job ở tương lai => ván đã xác nhận trước mốc bị bỏ qua (không quét ván cũ).
  PERFORM public.match_history_set_min_confirmed_at(now() + interval '1 day');
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '0 seconds');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('no_claim_when_confirmed_before_cutoff',
    array_length(v_claimed, 1) IS NULL,
    jsonb_build_object('claimed', v_claimed));
  PERFORM public.match_history_finish_run(NULL);

  -- Đặt mốc bật job (chỉ ván xác nhận SAU mốc này mới được quét).
  -- Trên prod có ván pending thật xác nhận trước ~26 phút; mốc 12 phút cô lập đúng 3 ván seed
  -- (confirmed_at -8..-3 phút), không đụng dữ liệu thật.
  PERFORM public.match_history_set_min_confirmed_at(now() - interval '12 minutes');

  -- (1) Claim: pending + error (dưới max), bao gồm CẢ ván tournament do BTC xác nhận.
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '0 seconds');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('claim_pending_error_and_btc',
    v_claimed @> ARRAY[v_g_pending, v_g_error, v_g_btc]
    AND NOT (v_claimed && ARRAY[v_g_exhausted, v_g_linked, v_g_cancelled, v_g_unconfirmed]),
    jsonb_build_object('claimed', v_claimed));

  -- (2) Không chạy trùng: tick thứ 2 trong cùng transaction/lease -> rỗng.
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '0 seconds');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('no_overlap_active_lease', array_length(v_claimed, 1) IS NULL,
    jsonb_build_object('second_claim', v_claimed));

  -- (3) finish_attempt: provider lỗi trước RPC -> delta=1, vẫn 'error' khi chưa đạt max.
  v_status := public.match_history_finish_attempt(v_g_btc, 'error', 'provider timeout', 1);
  SELECT attempts, last_error INTO v_attempts, v_last_error FROM public.game_context WHERE game_id = v_g_btc;
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('finish_attempt_provider_error_delta1',
    v_status = 'error' AND v_attempts = 3 AND v_last_error = 'provider timeout',
    jsonb_build_object('status', v_status, 'attempts', v_attempts, 'last_error', v_last_error));

  -- (4) Đạt giới hạn số lần thử -> exhausted (logical), lưu 'error' + cờ trong last_error.
  v_status := public.match_history_finish_attempt(v_g_error, 'error', 'provider timeout', 1);
  SELECT sync_status, attempts, last_error INTO v_status, v_attempts, v_last_error
  FROM public.game_context WHERE game_id = v_g_error;
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('max_attempts_becomes_exhausted',
    v_status = 'error'
    AND v_attempts = public.match_history_sync_max_attempts()
    AND v_last_error LIKE 'MAX_ATTEMPTS_EXHAUSTED:%',
    jsonb_build_object('stored_status', v_status, 'attempts', v_attempts, 'last_error', v_last_error));

  -- (5) matched là terminal, xóa last_error.
  v_status := public.match_history_finish_attempt(v_g_pending, 'matched', NULL, 0);
  SELECT sync_status, last_error INTO v_status, v_last_error FROM public.game_context WHERE game_id = v_g_pending;
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('finish_attempt_matched_terminal',
    v_status = 'matched' AND v_last_error IS NULL,
    jsonb_build_object('status', v_status, 'last_error', v_last_error));

  -- (6) Audit run được cập nhật theo kết quả.
  INSERT INTO huy67_sync_results(step, ok, detail)
  SELECT 'run_audit_counters', claimed = 3 AND matched = 1 AND errors = 1 AND exhausted = 1,
    jsonb_build_object('claimed', claimed, 'matched', matched, 'errors', errors, 'exhausted', exhausted)
  FROM public.match_history_sync_runs ORDER BY id DESC LIMIT 1;

  -- (7) finish_run nhả lease và đóng audit row.
  PERFORM public.match_history_finish_run(NULL);
  SELECT lease_until INTO v_lease_until FROM public.match_history_sync_state WHERE id = true;
  SELECT finished_at INTO v_run_finished FROM public.match_history_sync_runs ORDER BY id DESC LIMIT 1;
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('finish_run_releases_lease', v_lease_until <= now() AND v_run_finished IS NOT NULL,
    jsonb_build_object('lease_until', v_lease_until, 'run_finished', v_run_finished));

  -- (8) Cooldown: ngay sau finish_run, tick mới không lấy lại các ván vừa xử lý nếu cooldown > 0.
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '2 minutes');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('cooldown_blocks_immediate_reclaim', array_length(v_claimed, 1) IS NULL,
    jsonb_build_object('claimed', v_claimed));

  -- (9) Lease chủ động từ run khác chặn claim.
  UPDATE public.match_history_sync_state
  SET lease_owner = 'other-job', lease_until = now() + interval '5 minutes';
  SELECT coalesce(array_agg(game_id), '{}'::uuid[]) INTO v_claimed
  FROM public.match_history_sync_claim_batch(10, '0 seconds');
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('foreign_active_lease_blocks_claim', array_length(v_claimed, 1) IS NULL,
    jsonb_build_object('claimed', v_claimed));
  PERFORM public.match_history_finish_run(NULL);

  -- (10) Tham số không hợp lệ bị từ chối (test thực, không stub).
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('invalid_params_rejected',
    pg_temp.expect_claim_rejected(0, '0 seconds')
    AND pg_temp.expect_claim_rejected(51, '0 seconds')
    AND pg_temp.expect_claim_rejected(10, '-1 second')
    AND pg_temp.expect_claim_rejected(10, '0 seconds', 0)
    AND pg_temp.expect_cron_rejected('http://insecure.example.com/sync-tick'),
    jsonb_build_object(
      'limit_0', pg_temp.expect_claim_rejected(0, '0 seconds'),
      'limit_51', pg_temp.expect_claim_rejected(51, '0 seconds'),
      'negative_cooldown', pg_temp.expect_claim_rejected(10, '-1 second'),
      'max_attempts_0', pg_temp.expect_claim_rejected(10, '0 seconds', 0),
      'insecure_cron_url', pg_temp.expect_cron_rejected('http://insecure.example.com/sync-tick')
    ));

  -- (11) Vault job secret: xoay, xác thực constant-time, KHÔNG trả secret.
  v_rotated := public.match_history_rotate_job_secret();
  SELECT decrypted_secret INTO v_secret FROM vault.decrypted_secrets WHERE name = 'match_history_job_secret';
  INSERT INTO huy67_sync_results(step, ok, detail)
  VALUES ('vault_job_secret_verify',
    v_rotated = 'rotated'
    AND v_secret IS NOT NULL AND length(v_secret) = 64
    AND public.match_history_verify_job_secret(v_secret)
    AND NOT public.match_history_verify_job_secret(left(v_secret, 63) || CASE WHEN right(v_secret, 1) = '0' THEN '1' ELSE '0' END)
    AND NOT public.match_history_verify_job_secret(NULL)
    AND NOT public.match_history_verify_job_secret('short'),
    jsonb_build_object('rotated', v_rotated, 'length', length(v_secret), 'valid_accepted', public.match_history_verify_job_secret(v_secret)));

  -- (12) ACL: anon/authenticated không gọi được job functions; service_role được.
  INSERT INTO huy67_sync_results(step, ok, detail)
  SELECT 'job_acl',
    NOT has_function_privilege('anon', 'public.match_history_sync_claim_batch(int,interval,int,interval)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.match_history_sync_claim_batch(int,interval,int,interval)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.match_history_finish_attempt(uuid,text,text,int)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.match_history_finish_run(text)', 'EXECUTE')
    AND NOT has_function_privilege('service_role', 'public.match_history_rotate_job_secret()', 'EXECUTE')
    AND NOT has_function_privilege('service_role', 'public.match_history_sync_cron_register(text)', 'EXECUTE')
    AND NOT has_table_privilege('anon', 'public.match_history_sync_state', 'SELECT')
    AND has_function_privilege('service_role', 'public.match_history_sync_claim_batch(int,interval,int,interval)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.match_history_verify_job_secret(text)', 'EXECUTE')
    AND has_table_privilege('service_role', 'public.match_history_sync_runs', 'SELECT'),
    jsonb_build_object(
      'anon_claim', has_function_privilege('anon', 'public.match_history_sync_claim_batch(int,interval,int,interval)', 'EXECUTE'),
      'auth_finish', has_function_privilege('authenticated', 'public.match_history_finish_run(text)', 'EXECUTE'),
      'service_rotate', has_function_privilege('service_role', 'public.match_history_rotate_job_secret()', 'EXECUTE')
    );
END $$;

SELECT step, ok, detail FROM huy67_sync_results ORDER BY step;
ROLLBACK;
