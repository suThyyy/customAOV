-- READ ONLY. Every ok must be true before migration 30.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('migration 29 applied',to_regprocedure('public.read_avatars(uuid[])') is not null and exists(select from storage.buckets where id='avatars')),
 ('super admin check',to_regprocedure('public.require_super_admin()') is not null and to_regprocedure('public.platform_target(uuid,uuid)') is not null),
 ('deletes reach RLS',has_table_privilege('authenticated','storage.objects','DELETE') and has_table_privilege('authenticated','storage.objects','SELECT')),
 ('not applied yet',to_regprocedure('public.remove_account_avatar(uuid,text,text)') is null))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
