-- READ ONLY. Every ok must be true after migration 27.
with tables(name) as (values ('broadcast_v2_channels'),('broadcast_v2_drafts'),('broadcast_v2_commands'),('broadcast_v2_presence')),
functions(sig,anonymous) as (values
 ('open_broadcast_v2(uuid,uuid)',false),('read_broadcast_control_v2(uuid,uuid)',false),
 ('preview_broadcast_v2(uuid,jsonb)',false),('save_broadcast_draft_v2(uuid,jsonb)',false),
 ('command_broadcast_v2(uuid,jsonb)',false),('read_broadcast_output_v2(uuid,bigint,jsonb)',true)),
checks(name,ok) as (
 select 'table '||name,coalesce(c.relrowsecurity and not has_table_privilege('authenticated',c.oid,'SELECT'),false)
 from tables left join pg_class c on c.oid=to_regclass('public.'||name)
 union all select 'function '||sig,coalesce(p.prosecdef and has_function_privilege('anon',p.oid,'EXECUTE')=anonymous
  and has_function_privilege('authenticated',p.oid,'EXECUTE') and not has_function_privilege('service_role',p.oid,'EXECUTE'),false)
 from functions left join pg_proc p on p.oid=to_regprocedure('public.'||sig)
 union all select 'draft transfer trigger',exists(select from pg_trigger
  where tgrelid='public.room_series'::regclass and tgname='broadcast_v2_draft_series' and tgenabled='O')
 union all select 'write guard '||name,to_regprocedure('public.install_platform_write_guards()') is null or exists(select from pg_trigger
  where tgrelid=to_regclass('public.'||name) and tgname='a0_platform_write_guard' and tgenabled='O') from tables
 union all select 'private helpers',not exists(select from pg_proc p where p.oid=any(array[
  to_regprocedure('public.broadcast_v2_authorize(uuid)'),to_regprocedure('public.broadcast_v2_editing(uuid,uuid)'),
  to_regprocedure('public.broadcast_v2_state(uuid,uuid)'),to_regprocedure('public.broadcast_v2_transfer_draft()'),
  to_regprocedure('public.broadcast_v2_result_at(uuid,jsonb)')])
  and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))))
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
