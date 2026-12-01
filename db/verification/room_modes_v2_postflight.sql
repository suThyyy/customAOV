-- READ ONLY. Run on an approved disposable fixture. Production use needs separate permission.
select c.relname, c.relrowsecurity,
 not has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE') as client_writes_denied,
 not has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as guest_denied
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in
 ('game_players','game_roster_snapshots','room_game_preparations','room_command_receipts','room_modes_release');

select g.id as game_id,h.source_version,h.snapshot_origin,h.sealed,
 h.game_id is not null and count(p.member_id)=10 and count(*) filter(where p.team='a')=5 and count(*) filter(where p.team='b')=5 as roster_valid
from public.series_games g left join public.game_roster_snapshots h on h.game_id=g.id
left join public.game_players p on p.game_id=g.id group by g.id,h.game_id;

select s.id, s.blue_wins=coalesce(count(*) filter(where g.winner='a' and g.ended_at is not null),0)
 and s.red_wins=coalesce(count(*) filter(where g.winner='b' and g.ended_at is not null),0) as score_valid
from public.room_series s left join public.series_games g on g.series_id=s.id
where s.rules_version=2 group by s.id;

select room_id,count(*) as active_queue from public.room_queue_entries
where status in ('waiting','selected') group by room_id having count(*)>50;

select singleton,create_enabled,operate_enabled,results_locked from public.room_modes_release;
