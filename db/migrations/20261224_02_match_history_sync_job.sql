-- HUY-67/68 bổ sung: đồng bộ phía server (job định kỳ) — CHƯA APPLY, chờ Owner duyệt
--
-- Mục tiêu: xử lý ván pending/error ngay cả khi không có JWT người dùng (kể cả ván
-- giải do BTC xác nhận qua command_competition_room/competition_core_confirm).
--
-- Thiết kế:
--  1) match_history_sync_state / match_history_sync_runs: lease + audit chạy job,
--     dùng pg_advisory_xact_lock + FOR UPDATE SKIP LOCKED để KHÔNG chạy trùng.
--  2) match_history_sync_claim_batch: chọn ván đã xác nhận (Host hoặc BTC),
--     pending/error, chưa quá giới hạn attempts, hết cooldown, chưa có link;
--     đánh dấu checked_at = now() ngay khi claim (lease).
--  3) match_history_finish_attempt / match_history_finish_run: chốt trạng thái,
--     đếm attempts, tự dừng khi đạt MAX_ATTEMPTS (giữ sync_status='error' theo
--     check constraint hiện có + last_error='MAX_ATTEMPTS_EXHAUSTED: ...'), nhả lease.
--  4) match_history_rotate_job_secret / match_history_verify_job_secret: secret
--     32 byte ngẫu nhiên trong Supabase Vault, so sánh constant-time, KHÔNG trả
--     secret về caller, KHÔNG ghi key vào git/Deno.env.
--  5) match_history_sync_cron_register: đăng ký pg_cron + pg_net (chỉ sau khi
--     Owner duyệt bật 2 extension) đọc secret từ vault.decrypted_secrets để gọi
--     Edge Function /functions/v1/match-history/sync-tick (verify_jwt=false).
--
-- Không sửa 0003, không sửa 20261224_01, không đụng ACL của sync_game/profile_stats.

DO $$
BEGIN
  IF to_regclass('public.game_context') IS NULL
     OR to_regprocedure('public.sync_game(uuid,jsonb,text,text)') IS NULL
     OR obj_description('public.sync_game(uuid,jsonb,text,text)'::regprocedure, 'pg_proc')
        IS DISTINCT FROM 'HUY-67 Case 2 v2 (2026-12-24)' THEN
    RAISE EXCEPTION 'Apply 20261224_01_game_match_history_case2 first';
  END IF;
  IF to_regclass('public.match_history_sync_state') IS NOT NULL THEN
    RAISE EXCEPTION '20261224_02_match_history_sync_job already applied. DO NOT REPLAY.';
  END IF;
END $$;--> statement-breakpoint

CREATE TABLE public.match_history_sync_state (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  lease_owner text NOT NULL,
  lease_until timestamptz NOT NULL,
  last_run_id bigint,
  last_run_at timestamptz,
  last_claimed int NOT NULL DEFAULT 0,
  last_error text,
  -- Mốc bật job: chỉ quét ván đã xác nhận SAU mốc này. NULL = chưa bật => không claim gì.
  min_confirmed_at timestamptz
);--> statement-breakpoint

CREATE TABLE public.match_history_sync_runs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  lease_owner text NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  claimed int NOT NULL DEFAULT 0,
  matched int NOT NULL DEFAULT 0,
  needs_review int NOT NULL DEFAULT 0,
  not_found int NOT NULL DEFAULT 0,
  errors int NOT NULL DEFAULT 0,
  exhausted int NOT NULL DEFAULT 0,
  last_error text
);--> statement-breakpoint

CREATE OR REPLACE FUNCTION public.match_history_sync_max_attempts()
RETURNS int LANGUAGE sql IMMUTABLE SET search_path = pg_catalog
AS $body$ SELECT 6 $body$;--> statement-breakpoint

CREATE OR REPLACE FUNCTION public.match_history_sync_claim_batch(
  p_limit int DEFAULT 10,
  p_cooldown interval DEFAULT '2 minutes',
  p_max_attempts int DEFAULT NULL,
  p_lease interval DEFAULT '5 minutes'
)
RETURNS TABLE (game_id uuid, room_id uuid, series_id uuid, mode text, attempts int, sync_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET lock_timeout = '5s'
AS $body$
DECLARE
  v_owner text := pg_backend_pid()::text || ':' || clock_timestamp()::text;
  v_max int := COALESCE(p_max_attempts, public.match_history_sync_max_attempts());
  v_ids uuid[] := '{}';
  v_count int := 0;
  v_run_id bigint;
  v_min_confirmed_at timestamptz;
BEGIN
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 50 THEN
    RAISE EXCEPTION 'p_limit phải nằm trong 1..50';
  END IF;
  IF p_cooldown IS NULL OR p_cooldown < interval '0 seconds' THEN
    RAISE EXCEPTION 'p_cooldown không hợp lệ';
  END IF;
  IF v_max < 1 OR v_max > 20 OR p_lease IS NULL OR p_lease < interval '1 second' THEN
    RAISE EXCEPTION 'Tham số job không hợp lệ';
  END IF;

  -- Khóa toàn cục theo transaction: hai tick chạy đồng thời không bao giờ claim cùng lúc.
  PERFORM pg_advisory_xact_lock(hashtextextended('match_history_sync_job', 0));

  -- Lease còn hiệu lực từ run khác -> bỏ qua (không chạy trùng).
  IF EXISTS (
    SELECT 1 FROM public.match_history_sync_state s
    WHERE s.lease_until > now() AND s.lease_owner <> v_owner
  ) THEN
    RETURN;
  END IF;

  -- Mốc bật job: NULL = chưa bật => không quét ván cũ / không claim gì.
  SELECT s.min_confirmed_at INTO v_min_confirmed_at
  FROM public.match_history_sync_state s WHERE s.id = true;
  IF v_min_confirmed_at IS NULL THEN
    RETURN;
  END IF;

  -- confirmed_at IS NOT NULL: Host (report_series_result/confirm_game_result_v2)
  -- HOẶC BTC giải (command_competition_room -> competition_core_confirm) đều set cột này.
  -- Không lọc confirmed_by / mode => bao gồm cả ván tournament do BTC xác nhận.
  -- Chỉ quét ván xác nhận SAU mốc bật job (không quét ván cũ).
  SELECT coalesce(array_agg(p.game_id ORDER BY p.due_at, p.game_id), '{}'::uuid[])
    INTO v_ids
  FROM (
    SELECT c.game_id, coalesce(c.checked_at, g.confirmed_at) AS due_at
    FROM public.game_context c
    JOIN public.series_games g ON g.id = c.game_id
    WHERE c.sync_status IN ('pending', 'error')
      AND c.attempts < v_max
      AND g.cancelled_at IS NULL
      AND g.confirmed_at IS NOT NULL
      AND g.confirmed_at >= v_min_confirmed_at
      AND g.winner IN ('a', 'b')
      AND NOT EXISTS (SELECT 1 FROM public.game_match_links l WHERE l.game_id = c.game_id)
      AND coalesce(c.checked_at, g.confirmed_at) <= now() - p_cooldown
    ORDER BY coalesce(c.checked_at, g.confirmed_at) ASC, c.game_id ASC
    LIMIT p_limit
    FOR UPDATE OF c SKIP LOCKED
  ) p;

  UPDATE public.game_context c SET checked_at = now() WHERE c.game_id = ANY(v_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;

  INSERT INTO public.match_history_sync_state(id, lease_owner, lease_until, last_run_at, last_claimed, last_error)
  VALUES (true, v_owner, now() + p_lease, now(), v_count, NULL)
  ON CONFLICT (id) DO UPDATE
    SET lease_owner = EXCLUDED.lease_owner, lease_until = EXCLUDED.lease_until,
        last_run_at = EXCLUDED.last_run_at, last_claimed = EXCLUDED.last_claimed,
        last_error = NULL
  RETURNING last_run_id INTO v_run_id;

  INSERT INTO public.match_history_sync_runs(lease_owner, claimed)
  VALUES (v_owner, v_count) RETURNING id INTO v_run_id;
  UPDATE public.match_history_sync_state SET last_run_id = v_run_id WHERE id = true;

  RETURN QUERY
  SELECT c.game_id, c.room_id, c.series_id, c.mode, c.attempts, c.sync_status
  FROM public.game_context c
  WHERE c.game_id = ANY(v_ids)
  ORDER BY c.game_id;
END;
$body$;--> statement-breakpoint

CREATE OR REPLACE FUNCTION public.match_history_finish_attempt(
  p_game uuid,
  p_status text,
  p_error text DEFAULT NULL,
  p_attempts_delta int DEFAULT 0
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET lock_timeout = '5s'
AS $body$
DECLARE
  v_attempts int;
  v_final text;
  v_stored text;
  v_max int := public.match_history_sync_max_attempts();
  v_run_id bigint;
BEGIN
  IF p_status NOT IN ('matched', 'needs_review', 'not_found', 'error', 'exhausted', 'skipped') THEN
    RAISE EXCEPTION 'p_status không hợp lệ';
  END IF;
  SELECT c.attempts INTO v_attempts FROM public.game_context c WHERE c.game_id = p_game FOR UPDATE;
  IF NOT FOUND THEN RETURN 'skipped'; END IF;

  -- sync_game đã tự tăng attempts 1 lần; p_attempts_delta=1 chỉ dùng khi provider lỗi trước RPC.
  v_attempts := v_attempts + GREATEST(0, LEAST(COALESCE(p_attempts_delta, 0), 10));
  IF p_status IN ('matched', 'needs_review', 'skipped') THEN
    v_final := p_status;
  ELSIF p_status = 'exhausted' OR v_attempts >= v_max THEN
    v_final := 'exhausted';
  ELSE
    v_final := p_status;
  END IF;

  -- game_context.sync_status có CHECK chỉ cho phép pending/matched/not_found/needs_review/error.
  -- Khi hết lượt thử, giữ 'error' + cờ MAX_ATTEMPTS_EXHAUSTED trong last_error, job không claim lại
  -- vì attempts >= max; Host/BTC vẫn có thể sync thủ công nếu dữ liệu provider xuất hiện muộn.
  v_stored := CASE WHEN v_final = 'exhausted' THEN 'error' ELSE v_final END;
  UPDATE public.game_context
  SET attempts = v_attempts,
      sync_status = v_stored,
      checked_at = now(),
      last_error = CASE
        WHEN v_final IN ('matched', 'needs_review', 'skipped') THEN NULL
        WHEN v_final = 'exhausted' THEN 'MAX_ATTEMPTS_EXHAUSTED: ' || left(COALESCE(p_error, 'provider error'), 440)
        ELSE left(p_error, 500)
      END
  WHERE game_id = p_game;

  SELECT last_run_id INTO v_run_id FROM public.match_history_sync_state WHERE id = true;
  IF v_run_id IS NOT NULL THEN
    UPDATE public.match_history_sync_runs r
    SET matched = matched + (v_final = 'matched')::int,
        needs_review = needs_review + (v_final = 'needs_review')::int,
        not_found = not_found + (v_final = 'not_found')::int,
        errors = errors + (v_final = 'error')::int,
        exhausted = exhausted + (v_final = 'exhausted')::int,
        last_error = CASE WHEN p_error IS NOT NULL THEN left(p_error, 500) ELSE r.last_error END
    WHERE r.id = v_run_id AND r.finished_at IS NULL;
  END IF;
  RETURN v_final;
END;
$body$;--> statement-breakpoint

CREATE OR REPLACE FUNCTION public.match_history_finish_run(p_error text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $body$
DECLARE v_run_id bigint;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('match_history_sync_job', 0));
  SELECT last_run_id INTO v_run_id FROM public.match_history_sync_state WHERE id = true;
  UPDATE public.match_history_sync_runs
  SET finished_at = now(), last_error = left(p_error, 500)
  WHERE id = v_run_id AND finished_at IS NULL;
  UPDATE public.match_history_sync_state
  SET lease_until = now() - interval '1 second', last_error = left(p_error, 500)
  WHERE id = true;
END;
$body$;--> statement-breakpoint

-- Tạo/xoay secret job trong Supabase Vault. Giá trị KHÔNG bao giờ được trả về hay ghi vào git.
CREATE OR REPLACE FUNCTION public.match_history_rotate_job_secret()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $body$
DECLARE
  v_secret text := encode(extensions.gen_random_bytes(32), 'hex');
  v_id uuid;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Chi postgres duoc xoay secret job';
  END IF;
  SELECT id INTO v_id FROM vault.decrypted_secrets WHERE name = 'match_history_job_secret';
  IF v_id IS NULL THEN
    PERFORM vault.create_secret(
      v_secret, 'match_history_job_secret',
      'HUY-67 server sync job secret (khong luu trong git)'
    );
  ELSE
    PERFORM vault.update_secret(
      v_id, v_secret, new_description => 'HUY-67 server sync job secret (khong luu trong git)'
    );
  END IF;
  RETURN 'rotated';
END;
$body$;--> statement-breakpoint

-- So sánh constant-time (XOR từng byte) giữa header job và secret trong Vault.
-- Không trả secret, không nhận JWT người dùng.
CREATE OR REPLACE FUNCTION public.match_history_verify_job_secret(p_secret text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, vault
AS $body$
DECLARE
  v_expected text;
  a bytea;
  b bytea;
  i int;
  diff int := 0;
BEGIN
  IF p_secret IS NULL OR length(p_secret) <> 64 THEN
    RETURN false;
  END IF;
  SELECT decrypted_secret INTO v_expected
  FROM vault.decrypted_secrets WHERE name = 'match_history_job_secret';
  IF v_expected IS NULL THEN
    RETURN false;
  END IF;
  a := convert_to(v_expected, 'UTF8');
  b := convert_to(p_secret, 'UTF8');
  IF octet_length(a) <> octet_length(b) THEN
    RETURN false;
  END IF;
  FOR i IN 1..octet_length(a) LOOP
    diff := diff | (get_byte(a, i - 1) # get_byte(b, i - 1));
  END LOOP;
  RETURN diff = 0;
END;
$body$;--> statement-breakpoint

-- Đặt mốc bật job. NULL = chưa bật (claim không quét gì). Chỉ postgres.
CREATE OR REPLACE FUNCTION public.match_history_set_min_confirmed_at(p_at timestamptz)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $body$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Chi postgres duoc dat moc job';
  END IF;
  INSERT INTO public.match_history_sync_state(id, lease_owner, lease_until, min_confirmed_at)
  VALUES (true, 'init', now() - interval '1 second', p_at)
  ON CONFLICT (id) DO UPDATE SET min_confirmed_at = EXCLUDED.min_confirmed_at;
END;
$body$;--> statement-breakpoint

-- Đăng ký pg_cron + pg_net sau khi Owner bật 2 extension này.
-- Chạy: SELECT public.match_history_sync_cron_register('https://<project-ref>.supabase.co/functions/v1/match-history/sync-tick');
CREATE OR REPLACE FUNCTION public.match_history_sync_cron_register(p_function_url text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $body$
DECLARE
  v_secret text;
  v_job_id bigint;
  v_cmd text;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Chi postgres duoc dang ky cron';
  END IF;
  IF p_function_url IS NULL OR p_function_url NOT LIKE 'https://%' THEN
    RAISE EXCEPTION 'p_function_url phai la https URL cua Edge Function';
  END IF;
  IF to_regclass('vault.decrypted_secrets') IS NULL
     OR NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'schedule' AND pronamespace = 'cron'::regnamespace)
     OR NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'http_post' AND pronamespace = 'net'::regnamespace) THEN
    RAISE EXCEPTION 'Can bat pg_cron, pg_net va supabase_vault truoc';
  END IF;
  SELECT decrypted_secret INTO v_secret FROM vault.decrypted_secrets WHERE name = 'match_history_job_secret';
  IF v_secret IS NULL THEN
    RAISE EXCEPTION 'Chay public.match_history_rotate_job_secret() truoc';
  END IF;

  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'match-history-sync-tick') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'match-history-sync-tick';
  END IF;

  v_cmd := format(
    $cmd$SELECT net.http_post(url := %L, headers := jsonb_build_object('content-type', 'application/json', 'x-match-history-job-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'match_history_job_secret')), body := '{}'::jsonb, timeout_milliseconds := 10000);$cmd$,
    p_function_url
  );
  v_job_id := cron.schedule('match-history-sync-tick', '*/2 * * * *', v_cmd);
  RETURN 'scheduled:' || v_job_id::text;
END;
$body$;--> statement-breakpoint

-- ACL: không cho anon/authenticated đọc/gọi trực tiếp; chỉ service_role (Edge Function) + postgres (cron).
REVOKE ALL ON TABLE public.match_history_sync_state FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.match_history_sync_runs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.match_history_sync_state, public.match_history_sync_runs TO service_role;

REVOKE ALL ON FUNCTION public.match_history_sync_max_attempts() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.match_history_sync_claim_batch(int, interval, int, interval) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.match_history_finish_attempt(uuid, text, text, int) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.match_history_finish_run(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.match_history_rotate_job_secret() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.match_history_verify_job_secret(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.match_history_sync_cron_register(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.match_history_set_min_confirmed_at(timestamptz) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.match_history_sync_max_attempts() TO service_role;
GRANT EXECUTE ON FUNCTION public.match_history_sync_claim_batch(int, interval, int, interval) TO service_role;
GRANT EXECUTE ON FUNCTION public.match_history_finish_attempt(uuid, text, text, int) TO service_role;
GRANT EXECUTE ON FUNCTION public.match_history_finish_run(text) TO service_role;
GRANT EXECUTE ON FUNCTION public.match_history_verify_job_secret(text) TO service_role;
