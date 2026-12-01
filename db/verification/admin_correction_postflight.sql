-- READ ONLY; do not invoke correction as a smoke test.
begin transaction read only;
select p.prosecdef=false as invoker_required,p.proowner::regrole::text='postgres' as owner_valid,
 not has_function_privilege('anon',p.oid,'EXECUTE') as anon_denied,
 not has_function_privilege('authenticated',p.oid,'EXECUTE') as authenticated_denied,
 not has_function_privilege('service_role',p.oid,'EXECUTE') as service_denied
 ,not exists(select from aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   where a.grantee=0 and a.privilege_type='EXECUTE') as public_denied
from pg_proc p where p.oid=to_regprocedure('public.admin_correct_game_match_id(text,uuid,text,text,text)');
select to_regprocedure('public.admin_correct_game_result(text,uuid,text,text,text,text,text)') obsolete_signature_must_be_null;
select relrowsecurity,relacl,
 not has_table_privilege('anon',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as anon_denied,
 not has_table_privilege('authenticated',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as authenticated_denied,
 not has_table_privilege('service_role',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as service_denied
from pg_class where oid='public.admin_game_corrections'::regclass;
select count(*) as unconsumed_must_be_zero from public.admin_game_corrections where not consumed;
select create_enabled,operate_enabled,results_locked from public.room_modes_release;
rollback;
