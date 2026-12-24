-- READ ONLY. Every ok must be true after migration 29.
with anon_denied_rpcs(sig) as (values
 ('read_room_state_v2(uuid)'),('read_room_history_v2(uuid,integer,integer,integer)'),
 ('read_game_detail_v2(uuid)'),('read_game_lobby_code_v2(uuid)'),
 ('read_game_roster(uuid)'),('read_room_capabilities(uuid)'),
 ('read_open_room_state(uuid)'),('read_public_game_results(uuid)'),
 ('read_competition_room(uuid)'),('discover_rooms_v2()'),('discover_series_rooms()'),
 ('join_open_room(text,text)'),('leave_open_room(uuid)'),
 ('create_room_v2(uuid,text,text,integer,text,text,text)'),
 ('configure_room_v2(uuid,bigint,uuid,text,text)'),
 ('set_room_visibility_v2(uuid,bigint,uuid,text)'),
 ('set_room_format_v2(uuid,bigint,uuid,text,integer)'),
 ('prepare_game_v2(uuid,bigint,uuid)'),('add_room_player_v2(uuid,bigint,uuid,text)'),
 ('close_room_v2(uuid,bigint,uuid)'),('kick_room_member_v2(uuid,bigint,uuid,uuid)'),
 ('requeue_room_member_v2(uuid,bigint,uuid,uuid)'),
 ('save_preparation_lineup_v2(uuid,bigint,uuid,uuid,jsonb)'),
 ('swap_preparation_players_v2(uuid,bigint,uuid,uuid,uuid,uuid)'),
 ('fill_preparation_slot_v2(uuid,bigint,uuid,uuid,integer,uuid)'),
 ('start_game_v2(uuid,bigint,uuid,uuid)'),('assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)'),
 ('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)'),
 ('set_game_lobby_code_v2(uuid,bigint,uuid,uuid,text)'),
 ('cancel_game_v2(uuid,bigint,uuid,uuid)'),('abort_series_v2(uuid,bigint,uuid)'),
 ('upgrade_series_best_of_v2(uuid,bigint,uuid,integer)'),
 ('prepare_next_series_v2(uuid,bigint,uuid,boolean)'),
 ('rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)'),
 ('create_open_room()'),('create_series_room(text,integer,text,text,text)'),
 ('open_event_room(uuid,uuid)'),('open_competition_room(uuid,text)'),
 ('command_competition_room(uuid,bigint,uuid,jsonb)'),('close_room_as_platform(uuid,text)')),
room_tables(name) as (values
 ('rooms'),('room_members'),('room_queue_entries'),('room_current_players'),('game_lobby_codes'),
 ('series_games'),('room_series'),('game_players'),('room_game_preparations'),('room_command_receipts')),
checks(name,ok) as (
 select 'preview definition',coalesce(p.proowner='postgres'::regrole and l.lanname='plpgsql'
  and p.provolatile='s' and p.prosecdef and p.proconfig=array['search_path=pg_catalog, public']
  and md5(replace(p.prosrc,E'\r\n',E'\n'))='0040c7087c43be93544fe4ae723882df',false)
 from (values(1)) one
 left join pg_proc p on p.oid=to_regprocedure('public.read_room_invite_preview_v2(text)')
 left join pg_language l on l.oid=p.prolang
 union all select 'preview grants',coalesce(has_function_privilege('anon',p.oid,'EXECUTE')
  and has_function_privilege('authenticated',p.oid,'EXECUTE')
  and not has_function_privilege('service_role',p.oid,'EXECUTE')
  and not exists(select from aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a where a.grantee=0),false)
 from (values(1)) one
 left join pg_proc p on p.oid=to_regprocedure('public.read_room_invite_preview_v2(text)')
 union all select 'anon denied '||sig,coalesce(p.oid is not null and not has_function_privilege('anon',p.oid,'EXECUTE'),false)
 from anon_denied_rpcs left join pg_proc p on p.oid=to_regprocedure('public.'||sig)
 union all select 'only allowed v2 anon rpcs',not exists(select from pg_proc p
  where p.pronamespace='public'::regnamespace and p.proname like '%\_v2'
  and p.oid not in (to_regprocedure('public.read_room_invite_preview_v2(text)'),to_regprocedure('public.read_broadcast_output_v2(uuid,bigint,jsonb)'))
  and has_function_privilege('anon',p.oid,'EXECUTE'))
 union all select 'room table private '||name,coalesce(c.relrowsecurity
  and not has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'),false)
 from room_tables left join pg_class c on c.oid=to_regclass('public.'||name))
select case when bool_and(ok) over() then 'DONE' else 'STOP' end verdict,name,ok from checks;
