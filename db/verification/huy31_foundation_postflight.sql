-- Read-only. Reviewed local foundation evidence, not permission for Production SQL.
select g.id as game_id,
 h.game_id is not null and h.sealed and count(p.member_id)=10
  and count(*) filter(where p.team='a')=5 and count(*) filter(where p.team='b')=5 as passes
from public.series_games g
left join public.game_roster_snapshots h on h.game_id=g.id
left join public.game_players p on p.game_id=g.id
group by g.id,h.game_id,h.sealed;

select signature, has_function_privilege('authenticated',signature,'EXECUTE')=expected as passes
from (values
 ('public.capture_legacy_game_roster(uuid,text)',false),
 ('public.capture_started_legacy_game()',false),
 ('public.guard_game_player_snapshot()',false),
 ('public.guard_game_roster_header()',false),
 ('public.read_game_roster(uuid)',true),
 ('public.read_room_capabilities(uuid)',true),
 ('public.can_read_game_roster(uuid)',true)
) expected(signature,expected);

select c.relname,c.relrowsecurity
 and not has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE')
 and not has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') as passes
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in ('game_players','game_roster_snapshots','room_game_preparations','room_command_receipts');
