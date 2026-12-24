-- READ ONLY. Every ok must be true before migration 28.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('v2 channels',to_regclass('public.broadcast_v2_channels') is not null),
 ('app settings',to_regclass('public.app_settings') is not null),
 ('feature lookup',to_regprocedure('public.platform_feature(text)') is not null),
 ('not applied yet',to_regprocedure('public.guard_broadcast_v2_feature()') is null))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
