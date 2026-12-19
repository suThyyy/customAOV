-- Read-only catalog checks; no feature mutation or private account reads.
begin transaction read only;
do $$
declare sig text; fn oid; p record; role_name text;
 public_names text[]:=array['command_competition','open_competition_room','command_competition_room',
 'resolve_competition_tie','read_competition_teams','search_competition_members','read_competition',
 'read_competition_room','read_competition_achievements','validate_competition_invitation'];
begin
 foreach sig in array array['public.abort_series_v2(uuid,bigint,uuid)',
 'public.assign_series_game(uuid,bigint,uuid,text,jsonb)',
 'public.cancel_game_v2(uuid,bigint,uuid,uuid)',
 'public.close_open_room(uuid)',
 'public.configure_room_v2(uuid,bigint,uuid,text,text)',
 'public.confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)',
 'public.continue_open_room_queue(uuid)',
 'public.end_open_room_round(uuid)',
 'public.host_add_player_to_room(uuid,text)',
 'public.host_kick_room_member(uuid,uuid)',
 'public.host_requeue_room_member(uuid,uuid)',
 'public.leave_open_room(uuid)',
 'public.prepare_next_open_room_round(uuid)',
 'public.prepare_next_series_v2(uuid,bigint,uuid,boolean)',
 'public.replace_open_room_player(uuid,bigint,uuid)',
 'public.report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)',
 'public.requeue_room_member_v2(uuid,bigint,uuid,uuid)',
 'public.rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)',
 'public.save_open_room_lineup(uuid,bigint,jsonb)',
 'public.set_room_allocation_mode(uuid,bigint,text)',
 'public.set_room_format_v2(uuid,bigint,uuid,text,integer)',
 'public.set_room_play_style(uuid,bigint,text)',
 'public.set_room_visibility_v2(uuid,bigint,uuid,text)',
 'public.start_game_v2(uuid,bigint,uuid,uuid)',
 'public.start_open_room_round(uuid)',
 'public.start_series_game(uuid,bigint)',
 'public.swap_open_room_players(uuid,bigint,uuid,uuid)',
 'public.upgrade_series_best_of_v2(uuid,bigint,uuid,integer)',
 'public.room_v2_queue_command(uuid,bigint,uuid,text,jsonb)'] loop
  fn:=to_regprocedure(sig);
  if fn is null or position('competition_forbid_ordinary' in (select prosrc from pg_proc where oid=fn))=0
   then raise exception 'MISSING_TOURNAMENT_GUARD: %',sig;end if;
 end loop;
 foreach sig in array array['command_competition(uuid,jsonb)','open_competition_room(uuid,text)',
 'command_competition_room(uuid,bigint,uuid,jsonb)','resolve_competition_tie(uuid,bigint,integer,uuid[])',
 'read_competition_room(uuid)','competition_rebuild_resolution(uuid)',
 'competition_core_start(uuid,bigint,uuid,uuid)','competition_core_confirm(uuid,bigint,uuid,uuid,text,text,boolean)'] loop
  if to_regprocedure('public.'||sig) is null then raise exception 'MISSING_OBJECT: %',sig;end if;
 end loop;
 for p in select * from pg_proc where pronamespace='public'::regnamespace
  and (proname like 'competition_%' or proname=any(public_names)) loop
  if pg_get_userbyid(p.proowner)<>'postgres' or not coalesce(('search_path=pg_catalog, public'=any(p.proconfig)
    or 'search_path=pg_catalog, public, extensions'=any(p.proconfig) or 'search_path=pg_catalog'=any(p.proconfig)),false)
  then raise exception 'UNSAFE_OWNER_OR_PATH: %',p.proname;end if;
  if (p.proname=any(public_names) or p.proname in ('competition_core_start','competition_core_confirm')) and not p.prosecdef
  then raise exception 'DEFINER_REQUIRED: %',p.proname;end if;
  if has_function_privilege('authenticated',p.oid,'EXECUTE') is distinct from (p.proname=any(public_names))
   or has_function_privilege('anon',p.oid,'EXECUTE') is distinct from (p.proname='read_competition')
   or has_function_privilege('service_role',p.oid,'EXECUTE')
  then raise exception 'UNEXPECTED_RPC_GRANT: %',p.proname;end if;
 end loop;
 if (select count(*) from pg_class where relnamespace='public'::regnamespace and relname like 'competition_%' and relkind='r')<>10
 then raise exception 'TABLE_INVENTORY_MISMATCH';end if;
 for p in select * from pg_class where relnamespace='public'::regnamespace and relname like 'competition_%' and relkind='r' loop
  if not p.relrowsecurity then raise exception 'RLS_MISSING: %',p.relname;end if;
  foreach role_name in array array['anon','authenticated','service_role'] loop
   if has_table_privilege(role_name,p.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
   then raise exception 'PRIVATE_TABLE_EXPOSED: % %',role_name,p.relname;end if;
  end loop;
 end loop;
 foreach sig in array array['competition_room_direct_guard','competition_game_immutable','competition_result_immutable'] loop
  if not exists(select from pg_trigger where tgname=sig and tgenabled='O')
  then raise exception 'TRIGGER_MISSING: %',sig;end if;
 end loop;
 if to_regclass('public.competition_one_room') is null then raise exception 'ROOM_UNIQUENESS_MISSING';end if;
 if (select count(*) from pg_trigger where tgname='competition_child_direct_guard' and tgenabled='O')<>7
  or (select count(*) from pg_trigger where tgname='competition_truncate_guard' and tgenabled='O')<>8
 then raise exception 'DIRECT_MUTATION_GUARDS_MISSING';end if;
 if position('TOURNAMENT_OPERATION_REQUIRED' in (select prosrc from pg_proc where oid='public.join_open_room(text,text)'::regprocedure))=0
 then raise exception 'JOIN_GUARD_MISSING';end if;
end $$;
select c.relname,c.relrowsecurity,
 not has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as anon_denied,
 not has_table_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as authenticated_denied
from pg_class c where c.relnamespace='public'::regnamespace and c.relname like 'competition_%' and c.relkind='r';
select p.oid::regprocedure as signature,p.prosecdef,p.proconfig,
 has_function_privilege('anon',p.oid,'EXECUTE') as anon_execute,
 has_function_privilege('authenticated',p.oid,'EXECUTE') as authenticated_execute
from pg_proc p where p.pronamespace='public'::regnamespace and
 (p.proname like 'competition_%' or p.proname like '%_competition%' or p.proname='read_competition');
select conrelid::regclass,conname,pg_get_constraintdef(oid) from pg_constraint
where connamespace='public'::regnamespace and (conrelid::regclass::text like 'competition_%' or conname like 'competition_%');
select tablename,indexname,indexdef from pg_indexes where schemaname='public' and indexname like 'competition_%';
select tgrelid::regclass,tgname,pg_get_triggerdef(oid) from pg_trigger where tgname like 'competition_%';
select p.oid::regprocedure,position('competition_forbid_ordinary' in p.prosrc)>0 as tournament_guard
from pg_proc p where p.pronamespace='public'::regnamespace and p.proname in
 ('start_game_v2','confirm_game_result_v2','room_v2_queue_command','cancel_game_v2','abort_series_v2',
 'set_room_format_v2','upgrade_series_best_of_v2','prepare_next_series_v2','leave_open_room','continue_open_room_queue');
select position('TOURNAMENT_OPERATION_REQUIRED' in prosrc)>0 as tournament_join_denied from pg_proc where oid='public.join_open_room(text,text)'::regprocedure;
select position('competition_lock' in prosrc)>0 as community_lock_order from pg_proc where oid='public.command_community(uuid,integer,uuid,jsonb)'::regprocedure;
rollback;
