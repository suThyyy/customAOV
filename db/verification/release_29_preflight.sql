-- READ ONLY. Every ok must be true before migration 29.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('operator reads every object',(select rolsuper or rolbypassrls from pg_roles where rolname='postgres')),
 ('storage objects with RLS',coalesce((select relrowsecurity from pg_class where oid=to_regclass('storage.objects')),false)),
 ('can create buckets',has_table_privilege('storage.buckets','INSERT')),
 ('uploads reach RLS',has_table_privilege('authenticated','storage.objects','INSERT')),
 ('restriction lookup',to_regprocedure('public.account_restriction(uuid)') is not null),
 ('maintenance lookup',to_regprocedure('public.maintenance_active()') is not null),
 ('bucket is free',not exists(select from storage.buckets where id='avatars')),
 ('not applied yet',to_regprocedure('public.read_avatars(uuid[])') is null))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
