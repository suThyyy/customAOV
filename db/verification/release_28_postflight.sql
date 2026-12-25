-- READ ONLY. Every ok must be true after migration 28.
with checks(name,ok) as (
 select 'publish guard',exists(select from pg_trigger where tgrelid=to_regclass('public.broadcast_v2_channels')
  and tgname='platform_broadcast_v2_feature' and tgenabled='O')
 union all select 'switch-off trigger',exists(select from pg_trigger where tgrelid=to_regclass('public.app_settings')
  and tgname='platform_broadcast_v2_off' and tgenabled='O')
 union all select 'private '||sig,coalesce(not has_function_privilege('anon',to_regprocedure('public.'||sig),'EXECUTE')
  and not has_function_privilege('authenticated',to_regprocedure('public.'||sig),'EXECUTE'),false)
 from (values ('guard_broadcast_v2_feature()'),('hide_broadcast_v2_when_off()')) f(sig)
 union all select 'nothing on air while off',public.platform_feature('obs') or not exists(select from public.broadcast_v2_channels where presentation is not null))
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
