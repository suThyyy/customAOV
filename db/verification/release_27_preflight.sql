-- READ ONLY. Every ok must be true before migration 27.
with checks(name,ok) as (values
 ('operator',current_user='postgres'),
 ('v1 room broadcast',to_regclass('public.room_broadcasts') is not null),
 ('competition matches',to_regclass('public.competition_matches') is not null),
 ('hero catalog',to_regclass('public.series_hero_catalog') is not null),
 ('v2 absent',to_regclass('public.broadcast_v2_channels') is null))
select case when bool_and(ok) over() then 'READY' else 'STOP' end verdict,name,ok from checks;
