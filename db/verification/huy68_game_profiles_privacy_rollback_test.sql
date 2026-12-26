-- HUY-68 Step 1 rollback-test cho 20261225_01_game_profiles_privacy.sql
-- TRANSACTION ONLY: BEGIN; SET LOCAL lock_timeout='5s'; ... ROLLBACK; KHÔNG COMMIT.
-- Chạy bằng quyền postgres trên đúng project cần kiểm chứng; mọi thay đổi bị hoàn tác.

begin;
set local lock_timeout = '5s';

create temp table huy68_privacy_results(step text, ok boolean, detail jsonb) on commit drop;

-- Áp đúng thân migration 20261225_01 trong transaction để kiểm chứng hành vi thực.
revoke all on public.game_profiles from public, anon, authenticated;

grant select (
  id,
  user_id,
  ingame_name,
  current_tier,
  current_rank,
  main_roles,
  system_mmr,
  created_at
) on public.game_profiles to anon, authenticated;

create or replace function pg_temp.try_select(p_role text, p_expr text)
returns boolean language plpgsql as $$
begin
  perform set_config('role', p_role, true);
  execute format('select %s from public.game_profiles limit 1', p_expr);
  perform set_config('role', 'postgres', true);
  return true;
exception when insufficient_privilege then
  perform set_config('role', 'postgres', true);
  return false;
end $$;

do $$
declare
  v_safe_cols text[] := array[
    'id','user_id','ingame_name','current_tier','current_rank','main_roles','system_mmr','created_at'
  ];
  v_private_cols text[] := array['game_uid','world_id','uid_changed_at','uid_change_available_at'];
  v_role text;
  v_col text;
  v_all_safe boolean := true;
  v_all_private_blocked boolean := true;
  v_count_before bigint;
  v_count_after bigint;
begin
  select count(*) into v_count_before from public.game_profiles;

  foreach v_role in array array['anon','authenticated'] loop
    foreach v_col in array v_safe_cols loop
      v_all_safe := v_all_safe and has_column_privilege(v_role, 'public.game_profiles', v_col, 'SELECT');
    end loop;
    foreach v_col in array v_private_cols loop
      v_all_private_blocked := v_all_private_blocked
        and not has_column_privilege(v_role, 'public.game_profiles', v_col, 'SELECT');
    end loop;
  end loop;

  insert into huy68_privacy_results(step, ok, detail) values
    ('safe_column_grants_kept', v_all_safe, jsonb_build_object('columns', v_safe_cols)),
    ('private_column_grants_revoked', v_all_private_blocked, jsonb_build_object('columns', v_private_cols)),
    ('service_role_keeps_full_select',
      (select bool_and(has_column_privilege('service_role','public.game_profiles',c,'SELECT'))
       from unnest(v_safe_cols || v_private_cols) c)
      and has_table_privilege('service_role','public.game_profiles','UPDATE'),
      jsonb_build_object('role','service_role')),
    ('no_write_privileges_for_public_roles',
      not has_table_privilege('anon','public.game_profiles','INSERT')
      and not has_table_privilege('anon','public.game_profiles','DELETE')
      and not has_table_privilege('anon','public.game_profiles','TRUNCATE')
      and not has_table_privilege('anon','public.game_profiles','REFERENCES')
      and not has_table_privilege('authenticated','public.game_profiles','INSERT')
      and not has_table_privilege('authenticated','public.game_profiles','DELETE')
      and not has_table_privilege('authenticated','public.game_profiles','TRUNCATE')
      and not has_table_privilege('authenticated','public.game_profiles','REFERENCES'),
      jsonb_build_object('roles', array['anon','authenticated'])),
    ('rls_public_read_policy_unchanged',
      exists (
        select 1 from pg_policies
        where schemaname='public' and tablename='game_profiles'
          and policyname='Public Read Game Profiles'
          and cmd='SELECT' and qual='true'
          and roles = array['anon','authenticated']::name[]
      ),
      jsonb_build_object('policy','Public Read Game Profiles'));

  -- Kiểm chứng thực thi SELECT dưới từng role (không chỉ catalogue).
  insert into huy68_privacy_results(step, ok, detail) values
    ('anon_select_safe_columns_ok',
      pg_temp.try_select('anon','id, user_id, ingame_name, current_tier, current_rank, main_roles, system_mmr, created_at'),
      '{}'::jsonb),
    ('anon_select_star_and_private_denied',
      -- SQL '*' cần table-level SELECT; PostgREST '*' chỉ mở rộng các cột được grant.
      not pg_temp.try_select('anon','*')
      and not pg_temp.try_select('anon','game_uid')
      and not pg_temp.try_select('anon','world_id')
      and not pg_temp.try_select('anon','uid_changed_at')
      and not pg_temp.try_select('anon','uid_change_available_at'),
      '{}'::jsonb),
    ('authenticated_select_safe_columns_ok',
      pg_temp.try_select('authenticated','ingame_name, current_rank, main_roles'),
      '{}'::jsonb),
    ('authenticated_select_private_denied',
      not pg_temp.try_select('authenticated','game_uid')
      and not pg_temp.try_select('authenticated','world_id')
      and not pg_temp.try_select('authenticated','uid_changed_at')
      and not pg_temp.try_select('authenticated','uid_change_available_at'),
      '{}'::jsonb),
    ('service_role_select_private_ok',
      pg_temp.try_select('service_role','game_uid, world_id, uid_changed_at, uid_change_available_at'),
      '{}'::jsonb),
    ('uid_change_rpc_still_granted',
      has_function_privilege('authenticated','public.request_game_uid_change(text)','EXECUTE')
      and not has_function_privilege('anon','public.request_game_uid_change(text)','EXECUTE'),
      '{}'::jsonb),
    ('security_definer_readers_intact',
      (select bool_and(p.prosecdef)
       from pg_proc p
       where p.oid in (
         to_regprocedure('public.community_person(uuid)'),
         to_regprocedure('public.search_invitable_users(uuid,text)'),
         to_regprocedure('public.snapshot_player_uid()')
       )),
      '{}'::jsonb);

  select count(*) into v_count_after from public.game_profiles;
  insert into huy68_privacy_results(step, ok, detail) values
    ('no_data_change', v_count_before = v_count_after,
      jsonb_build_object('before', v_count_before, 'after', v_count_after));
end $$;

select step, ok, detail from huy68_privacy_results order by step;
rollback;
