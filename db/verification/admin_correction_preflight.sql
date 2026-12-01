-- READ ONLY. Required before separately approved09; no Game/account data.
begin transaction read only;
select current_user,version(),to_regclass('public.admin_game_corrections') must_be_null,
 to_regprocedure('public.admin_correct_game_match_id(text,uuid,text,text,text)') must_be_null,
 to_regprocedure('public.admin_correct_game_result(text,uuid,text,text,text,text,text)') obsolete_signature_must_be_null;
select p.oid,p.proowner::regrole,p.prosecdef,p.proconfig,md5(p.prosrc),pg_get_functiondef(p.oid)
from pg_proc p where p.oid=to_regprocedure('public.guard_finalized_game_v2()');
select tgname,tgenabled,pg_get_triggerdef(oid) from pg_trigger
where tgrelid='public.series_games'::regclass and not tgisinternal;
select a.attname,a.attgenerated,pg_get_expr(d.adbin,d.adrelid) as generated_expression
from pg_attribute a join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum
where a.attrelid='public.series_games'::regclass and a.attname='loser';
select singleton,create_enabled,operate_enabled,results_locked from public.room_modes_release;
rollback;
