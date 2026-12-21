begin read only;
do $audit$
declare item record; fn pg_proc; sig text;
begin
 for item in select * from (values
  ('public.competition_progress(uuid)','121c2688086f0054b3f6b58a6b2a10ed','p_id',false,false,'void'),
  ('public.command_competition_room(uuid,bigint,uuid,jsonb)','e128a19fe78f9dfc133b8b07d8367a6c','p_room_id,p_version,p_command_id,p_action',true,false,'jsonb'),
  ('public.read_competition(uuid,uuid)','addadae5cff2bb8ae08c50760646dd5d','p_tournament_id,p_community_id',true,true,'jsonb'),
  ('public.read_game_detail_v2(uuid)','cd7aac2fb56366071ef9627030d0de1b','p_game_id',true,false,'jsonb')
 ) x(signature,digest,args,auth_allowed,anon_allowed,ret) loop
  select * into strict fn from pg_proc where oid=to_regprocedure(item.signature);
  if md5(btrim(replace(fn.prosrc,E'\r\n',E'\n'),E' \t\r\n'))<>item.digest
   or array_to_string(fn.proargnames,',') is distinct from item.args
   or fn.prorettype<>item.ret::regtype or not fn.prosecdef or fn.proowner<>'postgres'::regrole
   or fn.proconfig is distinct from array['search_path=pg_catalog, public']
   or has_function_privilege('anon',fn.oid,'execute')<>item.anon_allowed
   or has_function_privilege('authenticated',fn.oid,'execute')<>item.auth_allowed
   or exists(select from aclexplode(coalesce(fn.proacl,acldefault('f',fn.proowner))) a
     where a.grantee not in (fn.proowner,'anon'::regrole,'authenticated'::regrole))
  then raise exception 'Contract drift: %',item.signature;end if;
 end loop;
 foreach sig in array array['community_person(uuid)','read_game_roster(uuid)','can_read_game_roster(uuid)',
  'huy9_can_access_room(uuid)','read_competition_room(uuid)','read_competition_achievements(uuid)',
  'community_uid()','community_role(uuid,uuid)','competition_core_start(uuid,bigint,uuid,uuid)',
  'competition_core_confirm(uuid,bigint,uuid,uuid,text,text,boolean)','command_competition(uuid,jsonb)','assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)'] loop
  if to_regprocedure('public.'||sig) is null then raise exception 'Missing dependency %',sig;end if;
 end loop;
 perform p.display_name,p.avatar_url,g.current_rank,g.main_roles[1],h.captured_at,h.sealed,gp.member_id,
  r.phase_v2,r.competition_team_a_id,r.competition_team_b_id,reg.historical_roster
 from public.profiles p,public.game_profiles g,public.game_roster_snapshots h,public.game_players gp,
  public.rooms r,public.competition_registrations reg where false;
 if exists(select from public.competition_registrations where jsonb_typeof(historical_roster)<>'array')
 or exists(select from pg_class where oid in ('public.game_players'::regclass,'public.game_roster_snapshots'::regclass,
  'public.competition_registrations'::regclass,'public.competition_matches'::regclass) and not relrowsecurity)
 or not exists(select from pg_constraint where conrelid='public.rooms'::regclass and contype='c'
  and pg_get_constraintdef(oid) like '%phase_v2%OPEN%PREPARING%IN_GAME%BETWEEN_GAMES%MATCH_COMPLETE%SERIES_COMPLETE%CLOSED%')
 or not exists(select from pg_trigger where tgrelid='public.game_players'::regclass and tgname='immutable_game_players' and tgenabled='O')
 then raise exception 'Baseline RLS, roster or phase constraint mismatch';end if;
 if not exists(select from pg_class where oid='public.competition_game_snapshots'::regclass and relrowsecurity
   and relowner='postgres'::regrole)
 or not exists(select from pg_trigger where tgrelid='public.competition_game_snapshots'::regclass
   and tgname='competition_snapshot_immutable' and tgenabled='O')
 or not exists(select from pg_constraint where conrelid='public.competition_game_snapshots'::regclass
   and contype='f' and confrelid='public.game_roster_snapshots'::regclass)
 or exists(select from pg_roles where rolname in ('anon','authenticated','service_role')
   and has_table_privilege(oid,'public.competition_game_snapshots','select,insert,update,delete,truncate'))
 then raise exception 'Unsafe game metadata access';end if;
 foreach sig in array array['competition_snapshot_member(uuid,boolean,timestamptz)','competition_detail_roster(uuid)'] loop
  select * into strict fn from pg_proc where oid=to_regprocedure('public.'||sig);
  if fn.proowner<>'postgres'::regrole or not fn.prosecdef or fn.proconfig is distinct from array['search_path=pg_catalog, public']
   or exists(select from aclexplode(coalesce(fn.proacl,acldefault('f',fn.proowner))) a where a.grantee<>fn.proowner)
  then raise exception 'Helper security drift %',sig;end if;
 end loop;
end $audit$;
select 'Snapshot 20 postflight PASS' as result;
commit;
