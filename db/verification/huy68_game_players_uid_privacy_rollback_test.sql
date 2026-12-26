-- HUY-68 Step 3 rollback-test cho 20261225_03_game_players_uid_privacy.sql
-- TRANSACTION ONLY: BEGIN; ... ROLLBACK; KHONG COMMIT.
-- Ch?y tr�n project prod d? ki?m ch?ng tru?c khi apply. M?i thay d?i b? ho�n t�c.

begin;

-- === APPLY MIGRATION 03 (transaction) ===
-- HUY-68 Step 3: khóa lộ UID qua game_players + roster/detail reads (CHƯA APPLY — chờ Owner duyệt).
-- Mục tiêu:
--   * authenticated không đọc trực tiếp game_players.game_uid/world_id.
--   * read_game_roster/competition_detail_roster/read_game_detail_v2 không trả UID/world_id.
--   * Giữ field FE đang dùng: game_id, member_id, display_name, slot, team, skill_mode, skill_value, skill_score + metadata roster.
-- Không sửa dữ liệu. Không đổi RLS policy. Không đổi quyền service_role/postgres.
-- Chạy sau 20261225_02_match_history_read_rpcs.sql.
-- Rollback-test: db/verification/huy68_game_players_uid_privacy_rollback_test.sql

begin;

-- 1) game_players: khóa đọc trực tiếp cột nhạy cảm (giống pattern Step 1).
revoke all on public.game_players from public, anon, authenticated;

grant select (
  game_id,
  member_id,
  display_name,
  slot,
  team,
  skill_mode,
  skill_value,
  skill_score
) on public.game_players to authenticated;

-- 2) read_game_roster: trả payload không chứa game_uid/world_id.
create or replace function public.read_game_roster(p_game_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare h public.game_roster_snapshots;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 select * into h from public.game_roster_snapshots where game_id=p_game_id and sealed
  and public.huy9_can_access_room(room_id);
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 return jsonb_build_object('game_id',h.game_id,'room_id',h.room_id,'snapshot_origin',h.snapshot_origin,
  'source_version',h.source_version,'captured_at',h.captured_at,
  'players',(select jsonb_agg(jsonb_build_object(
    'game_id', p.game_id,
    'member_id', p.member_id,
    'display_name', p.display_name,
    'slot', p.slot,
    'team', p.team,
    'skill_mode', p.skill_mode,
    'skill_value', p.skill_value,
    'skill_score', p.skill_score
  ) order by p.slot) from public.game_players p where game_id=h.game_id));
end $function$;

notify pgrst, 'reload schema';

-- === ROLLBACK TEST ===
create temp table huy68_uid_privacy_results(step text, ok boolean, detail jsonb) on commit drop;

create or replace function pg_temp.expect_42501(p_sql text)
returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when insufficient_privilege then
  return true;
when others then
  if sqlstate = '42501' then return true; end if;
  return false;
end $$;

create or replace function pg_temp.expect_error(p_sql text)
returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when others then
  return true;
end $$;

create or replace function pg_temp.set_auth(p_role text, p_uid uuid default null, p_is_anon boolean default false)
returns void language plpgsql as $$
begin
  perform set_config('role', p_role, true);
  if p_uid is null then
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', p_role, true);
    perform set_config('request.jwt.claims', jsonb_build_object('role', p_role)::text, true);
  else
    perform set_config('request.jwt.claim.sub', p_uid::text, true);
    perform set_config('request.jwt.claim.role', p_role, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', p_uid, 'role', p_role, 'is_anonymous', p_is_anon)::text, true);
  end if;
end $$;

create or replace function pg_temp.reset_auth()
returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

do $$
declare
  v_member uuid := '708b6a82-ef38-4321-b925-d38afced35f8';
  v_outsider uuid := '5eed0000-0000-4000-8000-000000000001';
  v_game_id uuid := 'e8eb023d-582e-4432-8b28-5ddcf00c4b5a';
  v_room_id uuid := 'e7b30082-9d09-42f1-8624-74f7e358727b';
  v_roster jsonb;
  v_detail jsonb;
  v_players jsonb;
  b1 boolean;
  b2 boolean;
  b3 boolean;
  b4 boolean;
  b5 boolean;
  b6 boolean;
begin
  -- A) column privileges: game_uid/world_id blocked for anon/authenticated
  insert into huy68_uid_privacy_results values
    ('anon_cannot_select_game_players_game_uid',
      not has_column_privilege('anon','public.game_players','game_uid','SELECT'),
      '{}'::jsonb),
    ('anon_cannot_select_game_players_world_id',
      not has_column_privilege('anon','public.game_players','world_id','SELECT'),
      '{}'::jsonb),
    ('auth_cannot_select_game_players_game_uid',
      not has_column_privilege('authenticated','public.game_players','game_uid','SELECT'),
      '{}'::jsonb),
    ('auth_cannot_select_game_players_world_id',
      not has_column_privilege('authenticated','public.game_players','world_id','SELECT'),
      '{}'::jsonb),
    ('auth_can_select_safe_game_player_columns',
      has_column_privilege('authenticated','public.game_players','member_id','SELECT')
      and has_column_privilege('authenticated','public.game_players','display_name','SELECT')
      and has_column_privilege('authenticated','public.game_players','slot','SELECT')
      and has_column_privilege('authenticated','public.game_players','team','SELECT')
      and has_column_privilege('authenticated','public.game_players','skill_mode','SELECT')
      and has_column_privilege('authenticated','public.game_players','skill_value','SELECT')
      and has_column_privilege('authenticated','public.game_players','skill_score','SELECT')
      and has_column_privilege('authenticated','public.game_players','game_id','SELECT'),
      '{}'::jsonb);

  -- B) direct table read as authenticated cannot access uid/world_id
  perform pg_temp.set_auth('authenticated', v_member, false);
  b1 := pg_temp.expect_error('select game_uid from public.game_players limit 1');
  b2 := pg_temp.expect_error('select world_id from public.game_players limit 1');
  perform pg_temp.reset_auth();
  insert into huy68_uid_privacy_results values
    ('auth_direct_select_game_uid_rejected', b1, '{}'::jsonb),
    ('auth_direct_select_world_id_rejected', b2, '{}'::jsonb);

  -- C) read_game_roster returns no uid/world_id keys and keeps required shape
  perform pg_temp.set_auth('authenticated', v_member, false);
  v_roster := public.read_game_roster(v_game_id);
  v_players := coalesce(v_roster->'players', '[]'::jsonb);
  b1 := (v_roster->>'game_id') = v_game_id::text
    and (v_roster->>'room_id') = v_room_id::text
    and jsonb_typeof(v_players) = 'array'
    and jsonb_array_length(v_players) = 10;
  b2 := not exists (
    select 1 from jsonb_array_elements(v_players) p
    where p ? 'game_uid' or p ? 'world_id'
  );
  b3 := not exists (
    select 1 from jsonb_array_elements(v_players) p
    where not (p ?& array['game_id','member_id','display_name','slot','team','skill_mode','skill_value','skill_score'])
  );
  perform pg_temp.reset_auth();
  insert into huy68_uid_privacy_results values
    ('read_game_roster_shape_ok', b1, jsonb_build_object('playerCount', jsonb_array_length(v_players))),
    ('read_game_roster_hides_uid_world_id', b2, '{}'::jsonb),
    ('read_game_roster_keeps_required_fields', b3, '{}'::jsonb);

  -- D) read_game_detail_v2 / competition_detail_roster also hide uid/world_id
  perform pg_temp.set_auth('authenticated', v_member, false);
  v_detail := public.read_game_detail_v2(v_game_id);
  v_players := coalesce(v_detail #> '{roster,players}', '[]'::jsonb);
  b4 := jsonb_typeof(v_players) = 'array' and jsonb_array_length(v_players) = 10;
  b5 := not exists (
    select 1 from jsonb_array_elements(v_players) p
    where p ? 'game_uid' or p ? 'world_id'
  );
  b6 := not exists (
    select 1 from jsonb_array_elements(v_players) p
    where not (p ?& array['game_id','member_id','display_name','slot','team','skill_mode','skill_value','skill_score'])
  );
  perform pg_temp.reset_auth();
  insert into huy68_uid_privacy_results values
    ('read_game_detail_v2_roster_shape_ok', b4, jsonb_build_object('playerCount', jsonb_array_length(v_players))),
    ('read_game_detail_v2_hides_uid_world_id', b5, '{}'::jsonb),
    ('read_game_detail_v2_keeps_required_fields', b6, '{}'::jsonb);

  -- E) access control still enforced
  perform pg_temp.set_auth('anon', null, false);
  b1 := pg_temp.expect_42501(format('select public.read_game_roster(%L::uuid)', v_game_id));
  perform pg_temp.reset_auth();
  insert into huy68_uid_privacy_results values ('anon_read_game_roster_rejected', b1, '{}'::jsonb);

  perform pg_temp.set_auth('authenticated', v_outsider, false);
  b2 := pg_temp.expect_42501(format('select public.read_game_roster(%L::uuid)', v_game_id));
  b3 := pg_temp.expect_42501(format('select public.read_game_detail_v2(%L::uuid)', v_game_id));
  perform pg_temp.reset_auth();
  insert into huy68_uid_privacy_results values
    ('outsider_read_game_roster_rejected', b2, '{}'::jsonb),
    ('outsider_read_game_detail_v2_rejected', b3, '{}'::jsonb);
end $$;

select step, ok, detail from huy68_uid_privacy_results order by step;
rollback;
