-- Migration 21 only. Reuse the guarded actor harness from supplementary acceptance.
-- Verify the selected project is disposable DEV and the SQL Editor role is postgres.
-- In the editor buffer ONLY, manually insert:
--   SET LOCAL competition.test_database = 'isolated';
-- immediately AFTER BEGIN below, then run the WHOLE buffer in one request.
-- Never save the confirmation SET in this file. Separate Editor requests may
-- use different sessions. On any error issue ROLLBACK before another attempt.
-- No fixture uses existing Accounts, Communities, Teams, events or Rooms.
BEGIN;
do $$
begin
 if current_setting('competition.test_database',true) is distinct from 'isolated' then
  raise exception 'ENV-01: explicitly confirm disposable DEV in the same transaction';
 end if;
 if current_user<>'postgres' then raise exception 'ENV-02: postgres fixture operator required';end if;
end $$;

create temporary table tt_acceptance_results(
 case_id text primary key, status text not null check(status='PASS'), detail text not null
) on commit drop;
create function pg_temp.tt_check(p_case text,p_condition boolean,p_detail text) returns void
language plpgsql as $$
begin
 if p_condition is distinct from true then raise exception '%: %',p_case,p_detail;end if;
 insert into pg_temp.tt_acceptance_results values(p_case,'PASS',p_detail);
end $$;

-- SECURITY INVOKER deliberately exercises authenticated EXECUTE grants.
-- Raw RPC results must be JSONB; UUID/composite results use explicit to_jsonb.
create function pg_temp.actor_query(p_actor uuid,p_sql text,p_capture boolean default true) returns jsonb
language plpgsql as $$
declare result jsonb;
begin
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_actor,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',p_actor::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 set local role authenticated;
 if p_capture then execute p_sql into result;else execute p_sql;end if;
 reset role;
 return result;
exception when others then reset role;raise;
end $$;
create function pg_temp.tt_reject(p_case text,p_actor uuid,p_sql text,p_message text) returns void
language plpgsql as $$
declare caught boolean:=false;
begin
 begin
  perform pg_temp.actor_query(p_actor,p_sql,false);
 exception when others then
  if sqlstate<>'P0001' or sqlerrm<>p_message then
   raise exception '%: expected P0001/%, received %/%',p_case,p_message,sqlstate,sqlerrm;
  end if;
  caught:=true;
 end;
 perform pg_temp.tt_check(p_case,caught,'RPC rejects with '||p_message);
end $$;
create function pg_temp.tt_command(p_actor uuid,p_action jsonb) returns jsonb language plpgsql as $$
begin
 return pg_temp.actor_query(p_actor,format('select public.command_competition(%L,%L::jsonb)',gen_random_uuid(),p_action));
end $$;
create function pg_temp.tt_event(p_actor uuid,p_id uuid,p_action jsonb) returns jsonb language plpgsql as $$
declare v bigint;
begin
 select t.version into strict v from public.competition_tournaments t where t.id=p_id;
 return pg_temp.tt_command(p_actor,p_action||jsonb_build_object('tournament_id',p_id,'version',v));
end $$;
create function pg_temp.tt_team(p_actor uuid,p_id uuid,p_action jsonb) returns jsonb language plpgsql as $$
declare v bigint;
begin
 select t.version into strict v from public.competition_teams t where t.id=p_id;
 return pg_temp.tt_command(p_actor,p_action||jsonb_build_object('team_id',p_id,'version',v));
end $$;
create function pg_temp.tt_room(p_actor uuid,p_id uuid,p_action jsonb,
 p_command uuid default null,p_version bigint default null) returns jsonb language plpgsql as $$
declare v bigint;
begin
 select r.version into strict v from public.rooms r where r.id=p_id;
 return pg_temp.actor_query(p_actor,format('select public.command_competition_room(%L,%s,%L,%L::jsonb)',
  p_id,coalesce(p_version,v),coalesce(p_command,gen_random_uuid()),p_action));
end $$;
create function pg_temp.tt_join_community(p_user uuid,p_community uuid) returns void language plpgsql as $$
declare v integer;
begin
 select c.version into strict v from public.communities c where c.id=p_community;
 perform pg_temp.actor_query(p_user,format('select public.command_community(%L,%s,%L,%L::jsonb)',
  p_community,v,gen_random_uuid(),'{"type":"join"}'),false);
end $$;
create function pg_temp.tt_account(p_community uuid) returns uuid language plpgsql as $$
declare u uuid:=gen_random_uuid();
begin
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 perform pg_temp.tt_join_community(u,p_community);
 return u;
end $$;
create function pg_temp.tt_make_event(p_host uuid,p_community uuid,p_format text,p_teams uuid[]) returns uuid
language plpgsql as $$
declare e uuid; response jsonb; capt uuid; v_team uuid; i integer;
begin
 response:=pg_temp.tt_command(p_host,jsonb_build_object('type','create_tournament','community_id',p_community,
  'name','Acceptance '||gen_random_uuid(),'scope','PUBLIC','format',p_format));
 e:=(response->>'tournament_id')::uuid;
 if e is null then raise exception 'SETUP-01: create_tournament response lacks UUID';end if;
 perform pg_temp.tt_event(p_host,e,'{"type":"publish"}');
 foreach v_team in array p_teams loop
  select t.captain_id into strict capt from public.competition_teams t where t.id=v_team;
  response:=pg_temp.tt_command(capt,jsonb_build_object('type','register_team','tournament_id',e,
   'team_id',v_team));
  perform pg_temp.tt_event(p_host,e,jsonb_build_object('type','review_registration',
   'registration_id',response->>'registration_id','decision','approve'));
 end loop;
 perform pg_temp.tt_event(p_host,e,'{"type":"close_registration"}');
 perform pg_temp.tt_event(p_host,e,'{"type":"generate"}');
 for i in 1..cardinality(p_teams) loop
  perform pg_temp.tt_event(p_host,e,jsonb_build_object('type','place','slot',i::text,'team_id',p_teams[i]));
 end loop;
 return e;
end $$;
create function pg_temp.tt_open(p_host uuid,p_event uuid,p_node text) returns uuid language plpgsql as $$
declare response jsonb;
begin
 response:=pg_temp.actor_query(p_host,format('select to_jsonb(public.open_competition_room(%L,%L))',p_event,p_node));
 return (response#>>'{}')::uuid;
end $$;
create function pg_temp.detail(actor uuid,event_id uuid) returns jsonb language sql as $$
 select pg_temp.actor_query(actor,format('select public.read_competition(%L)',event_id))
$$;

create function pg_temp.reject_event(case_name text,actor uuid,event_id uuid,action_data jsonb,expected text)
returns void language plpgsql as $$
declare v bigint;
begin
 select version into strict v from public.competition_tournaments where id=event_id;
 perform pg_temp.tt_reject(case_name,actor,format('select public.command_competition(%L,%L::jsonb)',
  gen_random_uuid(),action_data||jsonb_build_object('tournament_id',event_id,'version',v)),expected);
end $$;

do $$
declare host_id uuid:=gen_random_uuid(); host_c2 uuid:=gen_random_uuid(); c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();
 teams uuid[]:='{}'; users uuid[]:='{}'; captains uuid[]:='{}'; community_id uuid; u uuid;
 e uuid; rid uuid; rid2 uuid; final_room uuid; game1 uuid; game2 uuid; added uuid; moved uuid;
 response jsonb; frozen jsonb; players jsonb; action_data jsonb; i integer; j integer;
 first_node text:='v1:W1-1'; other_node text:='v1:W1-2'; final_node text:='v1:W2-1';
 open_sql text; lock_time timestamptz; room_version bigint;
begin
 insert into auth.users(id,email) values(host_id,host_id::text||'@example.invalid');
 perform public.assign_platform_role(host_id,'admin','isolated acceptance','Supplementary fixture organizer');
 perform pg_temp.actor_query(host_id,format('select to_jsonb(public.create_community(%L,%L::jsonb))',c1,
  jsonb_build_object('name','Acceptance C1 '||c1,'description','','rules','','join_mode','open','moderated',false)),false);
 -- Each fixture owner creates only one Community.
 insert into auth.users(id,email) values(host_c2,host_c2::text||'@example.invalid');
 perform public.assign_platform_role(host_c2,'admin','isolated acceptance','Supplementary C2 organizer');
 perform pg_temp.actor_query(host_c2,format('select to_jsonb(public.create_community(%L,%L::jsonb))',c2,
  jsonb_build_object('name','Acceptance C2 '||c2,'description','','rules','','join_mode','open','moderated',false)),false);
 for i in 1..4 loop
  community_id:=case when i=4 then c2 else c1 end;
  for j in 1..6 loop
   u:=pg_temp.tt_account(community_id);users:=array_append(users,u);
  end loop;
  captains:=array_append(captains,users[(i-1)*6+1]);
  response:=pg_temp.tt_command(captains[i],jsonb_build_object('type','request_team','community_id',community_id,'name','Acceptance Team '||i));
  response:=pg_temp.tt_command((case when i=4 then host_c2 else host_id end),jsonb_build_object('type','review_team','request_id',response->>'request_id','decision','approve'));
  teams:=array_append(teams,(response->>'team_id')::uuid);
  for j in 2..6 loop
   perform pg_temp.tt_team(captains[i],teams[i],jsonb_build_object('type','add_member','account_id',users[(i-1)*6+j]));
  end loop;
 end loop;

 e:=pg_temp.tt_make_event(host_id,c1,'SE',teams);
 open_sql:=format('select public.open_competition_room(%L,%L)',e,first_node);
 perform pg_temp.tt_check('L01',not exists(select from public.competition_registrations reg
  where reg.tournament_id=e and reg.historical_roster is not null),'Generate and place leave all rosters live');
 perform pg_temp.tt_reject('L02',captains[1],open_sql,'NOT_BTC');
 perform pg_temp.tt_reject('L03',host_id,format('select public.open_competition_room(%L,%L)',e,final_node),'MATCH_NOT_READY');
 perform pg_temp.tt_event(host_id,e,'{"type":"place","slot":"4","team_id":null}');
 perform pg_temp.tt_reject('L04',host_id,open_sql,'PLACEMENTS_INCOMPLETE');
 perform pg_temp.tt_event(host_id,e,jsonb_build_object('type','place','slot','4','team_id',teams[4]));

 -- Team 4 is not in the first match. Four fails, exactly five is sufficient.
 for i in 23..24 loop
  perform pg_temp.tt_team(captains[4],teams[4],jsonb_build_object('type','kick_member','account_id',users[i]));
 end loop;
 perform pg_temp.tt_reject('L05',host_id,open_sql,'INVALID_TOURNAMENT_ROSTER');
 perform pg_temp.tt_check('L06',(select locked_at is null and state='READY' from public.competition_tournaments where id=e)
  and not exists(select from public.rooms where competition_tournament_id=e)
  and not exists(select from public.competition_registrations where tournament_id=e and roster_locked_at is not null),
  'No partial locks, snapshots or Rooms on failure');
 perform pg_temp.tt_team(captains[4],teams[4],jsonb_build_object('type','add_member','account_id',users[23]));
 response:=pg_temp.detail(host_id,e);
 perform pg_temp.tt_check('L07',exists(select from jsonb_array_elements(response->'registrations') x
  where x->>'team_id'=teams[4]::text and jsonb_array_length(x->'roster')=5 and x->>'status'='approved'),
  'Live membership after generation, no second approval');

 -- Force a rollback after opening, before any durable change to this fixture.
 begin
  perform pg_temp.tt_open(host_id,e,first_node);
  raise exception 'ROLLBACK_OPEN';
 exception when raise_exception then
  if sqlerrm<>'ROLLBACK_OPEN' then raise; end if;
 end;
 perform pg_temp.tt_check('L30',not exists(select from public.rooms where competition_tournament_id=e)
  and not exists(select from public.competition_registrations where tournament_id=e and roster_locked_at is not null)
  and (select locked_at is null from public.competition_tournaments where id=e),'Opening and freezing are atomic');
 rid:=pg_temp.tt_open(host_id,e,first_node);
 select locked_at into strict lock_time from public.competition_tournaments where id=e and state='IN_PROGRESS';
 perform pg_temp.tt_check('L08',lock_time is not null and
  (select count(*)=4 and sum(jsonb_array_length(historical_roster))=23 from public.competition_registrations
   where tournament_id=e and roster_locked_at=lock_time) and
  (select phase_v2='OPEN' from public.rooms where id=rid),'First OPEN locks every team before any START');
 frozen:=pg_temp.detail(host_id,e)->'registrations';
 perform pg_temp.tt_check('L09',pg_temp.tt_open(host_id,e,first_node)=rid,'Opening again returns same Room');
 perform pg_temp.reject_event('L10',host_id,e,'{"type":"place","slot":"1"}','GRAPH_LOCKED_OR_MISSING');
 perform pg_temp.reject_event('L11',host_id,e,'{"type":"generate"}','GRAPH_LOCKED_OR_INVALID_STATE');
 perform pg_temp.reject_event('L12',host_id,e,'{"type":"edit_tournament","format":"DE"}','GRAPH_LOCKED');
 perform pg_temp.reject_event('L13',host_id,e,'{"type":"open_registration"}','GRAPH_EXISTS');
 perform pg_temp.reject_event('L14',captains[1],e,jsonb_build_object('type','register_team','team_id',teams[1]),'REGISTRATION_CLOSED');

 -- Transfer a reserve to the opponent, add a newcomer, change captain and identity.
 moved:=users[6]; added:=pg_temp.tt_account(c1);
 perform pg_temp.tt_team(captains[1],teams[1],jsonb_build_object('type','kick_member','account_id',moved));
 perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','add_member','account_id',moved));
 perform pg_temp.tt_team(captains[1],teams[1],jsonb_build_object('type','add_member','account_id',added));
 perform pg_temp.tt_team(captains[1],teams[1],'{"type":"edit_team","name":"Renamed","logo":"changed"}');
 perform pg_temp.tt_team(captains[1],teams[1],jsonb_build_object('type','appoint_captain','account_id',users[2]));
 perform pg_temp.tt_team(captains[3],teams[3],'{"type":"dissolve_team","confirm_name":"Acceptance Team 3"}');
 perform pg_temp.tt_check('L15',pg_temp.detail(host_id,e)->'registrations' @> frozen
  and frozen @> (pg_temp.detail(host_id,e)->'registrations'),'Roster, team identity and captain are frozen');
 perform pg_temp.tt_check('L16',exists(select from public.competition_team_members where team_id=teams[1] and account_id=added)
  and exists(select from public.competition_teams where id=teams[3] and deleted_at is not null),'Community changes succeeded');
 perform pg_temp.tt_reject('L17',added,format('select public.read_competition_room(%L)',rid),'NOT_ALLOWED');
 response:=pg_temp.actor_query(moved,format('select public.read_competition_room(%L)',rid));
 perform pg_temp.tt_check('L18',response->'live_roster' @> jsonb_build_array(jsonb_build_object('side','a','account_id',moved))
  and not (response->'live_roster' @> jsonb_build_array(jsonb_build_object('account_id',added)))
  and response->>'can_read_games'='false','Reserve keeps original side without starter access');
 select version into strict room_version from public.rooms where id=rid;
 action_data:=jsonb_build_object('type','lineup','players',jsonb_build_array(jsonb_build_object('account_id',added,'slot',1,'side','a')));
 perform pg_temp.tt_reject('L19',host_id,format('select public.command_competition_room(%L,%s,%L,%L::jsonb)',
  rid,room_version,gen_random_uuid(),action_data),'INELIGIBLE_STARTER');

 perform pg_temp.tt_event(host_id,e,jsonb_build_object('type','configure_match','node_id',first_node,
  'best_of',3,'scheduled_at','2030-01-01T00:00:00Z'));
 perform pg_temp.tt_check('L20',exists(select from public.competition_matches where room_id=rid and best_of=3
  and scheduled_at='2030-01-01T00:00:00Z'),'Schedule and BO remain editable after OPEN');
 players:='[]';
 for i in 1..5 loop
  players:=players||jsonb_build_array(jsonb_build_object('account_id',users[i],'side','a','slot',i),
   jsonb_build_object('account_id',users[i+6],'side','b','slot',i));
 end loop;
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','lineup','players',players));
 game1:=(pg_temp.tt_room(host_id,rid,'{"type":"start"}')->>'game_id')::uuid;
 perform pg_temp.tt_check('L21',exists(select from public.competition_game_snapshots s,
  lateral jsonb_each(s.players) x where s.game_id=game1 and x.value->>'account_id'=users[1]::text
  and x.value->>'captain'='true'),'Game retains tournament captain');
 perform pg_temp.reject_event('L22',host_id,e,jsonb_build_object('type','configure_match','node_id',first_node,'best_of',5),
  'MATCH_STARTED_OR_MISSING');
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','result','game_id',game1,'winner','a','confirm',true));
 perform pg_temp.tt_check('L23',exists(select from public.competition_matches where room_id=rid and score_a=1 and finalized_at is null),
  'No premature progression in BO3');
 players:=jsonb_set(players,'{8,account_id}',to_jsonb(moved));
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','lineup','players',players));
 game2:=(pg_temp.tt_room(host_id,rid,'{"type":"start"}')->>'game_id')::uuid;
 perform pg_temp.tt_check('L24',exists(select from public.game_players gp join public.room_members rm on rm.id=gp.member_id
  where gp.game_id=game2 and gp.team='a' and rm.user_id=moved)
  and not exists(select from public.game_players gp join public.room_members rm on rm.id=gp.member_id
  where gp.game_id=game1 and rm.user_id=moved),'Frozen reserve substitutes between Games, never rewrites Game 1');
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','result','game_id',game2,'winner','a','confirm',true));
 rid2:=pg_temp.tt_open(host_id,e,other_node);
 response:=pg_temp.actor_query(host_id,format('select public.read_competition_room(%L)',rid2));
 perform pg_temp.tt_check('L25',jsonb_array_length(response->'live_roster')=11
  and (select locked_at=lock_time from public.competition_tournaments where id=e),'Dissolved team still eligible on later OPEN');
 players:='[]';
 for i in 1..5 loop
  players:=players||jsonb_build_array(jsonb_build_object('account_id',users[i+12],'side','a','slot',i),
   jsonb_build_object('account_id',users[i+18],'side','b','slot',i));
 end loop;
 perform pg_temp.tt_room(host_id,rid2,jsonb_build_object('type','lineup','players',players));
 response:=pg_temp.tt_room(host_id,rid2,'{"type":"start"}');
 perform pg_temp.tt_check('L31',(select count(*)=10 from public.game_players where game_id=(response->>'game_id')::uuid),
  'Five starters without reserves can START against a dissolved Team');
 perform pg_temp.tt_room(host_id,rid2,jsonb_build_object('type','forfeit','loser_team_id',teams[4],'confirm',true,'reason','Fixture'));
 perform pg_temp.tt_check('L32',exists(select from public.series_games where id=(response->>'game_id')::uuid
  and cancelled_at is not null and winner is null),'Active forfeit cancels the Game without a fake win');
 final_room:=pg_temp.tt_open(host_id,e,final_node);
 perform pg_temp.tt_check('L26',exists(select from public.competition_matches where room_id=final_room
  and team_a=teams[1] and team_b=teams[3]),'PLAYED and FORFEIT propagate');
 perform pg_temp.tt_room(host_id,final_room,jsonb_build_object('type','forfeit','loser_team_id',teams[3],'confirm',true,'reason','Fixture'));
 perform pg_temp.tt_check('L27',(select state='COMPLETED' and champion_team_id=teams[1] from public.competition_tournaments where id=e)
  and (select count(*)=6 and bool_and(account_id=any(users[1:6]) and team_name='Acceptance Team 1')
   from public.competition_achievements where tournament_id=e),'Only frozen champions awarded');
 perform pg_temp.tt_check('L28',pg_temp.detail(host_id,e)->'registrations' @> frozen
  and frozen @> (pg_temp.detail(host_id,e)->'registrations'),'Completion preserves opening snapshot');
 begin
  update public.competition_registrations set historical_roster='[]' where tournament_id=e;
  raise exception 'Unexpected mutable snapshot';
 exception when raise_exception then
  if sqlerrm<>'TOURNAMENT_ROSTER_LOCKED' then raise;end if;
 end;
 perform pg_temp.tt_check('L29',not has_function_privilege('authenticated','public.competition_freeze_rosters(uuid)','execute')
  and not has_function_privilege('anon','public.competition_eligible(uuid,uuid,uuid)','execute'),'Internal helpers are private');
 set constraints all immediate;
 if (select count(*) from pg_temp.tt_acceptance_results)<>32 then raise exception 'Incomplete roster lock suite';end if;
end $$;
select * from pg_temp.tt_acceptance_results order by case_id;
select count(*) as assertions_passed,'PASS' as runtime_status from pg_temp.tt_acceptance_results;
rollback;
