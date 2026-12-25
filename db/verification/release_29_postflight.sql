-- READ ONLY. Every ok must be true after migration 29.
with checks(name,ok) as (
 select 'bucket',exists(select from storage.buckets where id='avatars' and public and file_size_limit=204800 and allowed_mime_types=array['image/jpeg'])
 union all select 'policies',(select count(*)=3 from pg_policies where schemaname='storage' and tablename='objects'
  and policyname like 'Avatar owner %' and roles='{authenticated}' and cmd in ('INSERT','SELECT','DELETE'))
 union all select 'read_avatars is public',has_function_privilege('anon','public.read_avatars(uuid[])','EXECUTE')
  and has_function_privilege('authenticated','public.read_avatars(uuid[])','EXECUTE')
 union all select 'upload check is for accounts',has_function_privilege('authenticated','public.can_upload_avatar(text)','EXECUTE')
  and not has_function_privilege('anon','public.can_upload_avatar(text)','EXECUTE')
 union all select 'profiles stay private',not exists(select from pg_policies where schemaname='public' and tablename='profiles'
  and cmd in ('SELECT','ALL') and policyname<>'Users Read Own Profile'))
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
