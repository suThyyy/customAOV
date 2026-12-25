-- READ ONLY. Every ok must be true after migration 30.
with rpcs(sig,volatility,hash) as (values
 ('set_competition_game_side(uuid,bigint,uuid,text)','v','986f98a5097e9f248f1d1a5fde81a0dc'),
 ('read_competition_game_sides(uuid)','s','45aa74db6e2cfb80153574872d65e10c')),
checks(name,ok) as (
 select 'definition '||sig,coalesce(p.proowner='postgres'::regrole and p.prosecdef and p.provolatile::text=volatility
  and p.proconfig=array['search_path=pg_catalog, public'] and md5(replace(p.prosrc,E'\r\n',E'\n'))=hash,false)
 from rpcs left join pg_proc p on p.oid=to_regprocedure('public.'||sig)
 union all select 'grants '||sig,coalesce(has_function_privilege('authenticated',p.oid,'EXECUTE')
  and not has_function_privilege('anon',p.oid,'EXECUTE') and not has_function_privilege('service_role',p.oid,'EXECUTE')
  and not exists(select from aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a where a.grantee=0),false)
 from rpcs left join pg_proc p on p.oid=to_regprocedure('public.'||sig)
 union all select 'table private',coalesce(c.relrowsecurity and c.relowner='postgres'::regrole
  and not exists(select from pg_policy where polrelid=c.oid)
  and not has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
  and not has_table_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
  and not has_table_privilege('service_role',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'),false)
 from (values(1)) one left join pg_class c on c.oid=to_regclass('public.competition_game_sides')
 union all select 'platform write guard',exists(select from pg_trigger
  where tgrelid=to_regclass('public.competition_game_sides') and tgname='a0_platform_write_guard' and tgenabled='O'))
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
