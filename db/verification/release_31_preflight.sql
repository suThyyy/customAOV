-- READ ONLY. Every ok must be true before migration 31.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('migration 28 guards',to_regprocedure('public.guard_broadcast_v2_feature()') is not null
  and to_regprocedure('public.hide_broadcast_v2_when_off()') is not null),
 ('migration 28 triggers',exists(select from pg_trigger where tgrelid=to_regclass('public.broadcast_v2_channels')
  and tgname='platform_broadcast_v2_feature' and tgenabled='O')
  and exists(select from pg_trigger where tgrelid=to_regclass('public.app_settings')
  and tgname='platform_broadcast_v2_off' and tgenabled='O')),
 ('preview rpc exists',to_regprocedure('public.read_room_invite_preview_v2(text)') is not null),
 ('migration 10 definition',coalesce((select md5(replace(prosrc,E'\r\n',E'\n'))='329ff071745fa8ad47665dc4b8364002'
  from pg_proc where oid=to_regprocedure('public.read_room_invite_preview_v2(text)')),false)),
 ('not applied yet',coalesce(not has_function_privilege('anon',to_regprocedure('public.read_room_invite_preview_v2(text)'),'EXECUTE'),false)))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
