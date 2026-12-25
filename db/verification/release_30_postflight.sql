-- READ ONLY. Every ok must be true after migration 30.
with checks(name,ok) as (
 select 'policies',(select count(*)=2 from pg_policies where schemaname='storage' and tablename='objects'
  and policyname like 'Avatar super admin %' and roles='{authenticated}' and cmd in ('SELECT','DELETE') and qual like '%can_remove_avatar%')
 union all select 'owner policies kept',(select count(*)=3 from pg_policies where schemaname='storage' and tablename='objects' and policyname like 'Avatar owner %')
 union all select f||' is for accounts',has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
  from unnest(array['public.can_remove_avatar(text)','public.remove_account_avatar(uuid,text,text)']) f)
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
