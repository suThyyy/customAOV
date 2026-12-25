-- READ ONLY. Every ok must be true before migration 30.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('platform write guards',to_regprocedure('public.install_platform_write_guards()') is not null),
 ('migration 26 cancel state',exists(select from pg_constraint
  where conrelid=to_regclass('public.competition_tournaments') and conname='competition_cancel_pair')),
 ('tournament room rpcs',to_regprocedure('public.command_competition_room(uuid,bigint,uuid,jsonb)') is not null
  and to_regprocedure('public.read_competition_room(uuid)') is not null),
 ('helpers',to_regprocedure('public.competition_lock()') is not null and to_regprocedure('public.competition_btc(uuid)') is not null
  and to_regprocedure('public.community_require_uid()') is not null and to_regprocedure('public.huy9_can_access_room(uuid)') is not null),
 ('not applied yet',to_regclass('public.competition_game_sides') is null
  and to_regprocedure('public.set_competition_game_side(uuid,bigint,uuid,text)') is null
  and to_regprocedure('public.read_competition_game_sides(uuid)') is null))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
