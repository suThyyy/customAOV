-- Migration 20 only. Reuse the guarded actor harness from supplementary acceptance.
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
create function pg_temp.tt_start(p_host uuid,p_room uuid) returns uuid language plpgsql as $$
declare players jsonb; response jsonb; m public.competition_matches;
begin
 select cm.* into strict m from public.competition_matches cm where cm.room_id=p_room;
 select jsonb_agg(jsonb_build_object('account_id',x.account_id,'side',x.side,'slot',x.pos) order by x.side,x.pos)
 into players from (
  select tm.account_id,case when tm.team_id=m.team_a then 'a' else 'b' end side,
   row_number() over(partition by tm.team_id order by tm.account_id) pos
  from public.competition_team_members tm where tm.team_id in(m.team_a,m.team_b)) x where x.pos<=5;
 perform pg_temp.tt_room(p_host,p_room,jsonb_build_object('type','lineup','players',players));
 response:=pg_temp.tt_room(p_host,p_room,'{"type":"start"}');
 if response->>'game_id' is null then raise exception 'SETUP-02: START response lacks Game UUID';end if;
 return (response->>'game_id')::uuid;
end $$;

create function pg_temp.detail(actor uuid,event_id uuid) returns jsonb language sql as $$
 select pg_temp.actor_query(actor,format('select public.read_competition(%L)',event_id))
$$;
create function pg_temp.phase(actor uuid,event_id uuid) returns text language sql as $$
 select pg_temp.detail(actor,event_id)#>>'{matches,0,room_phase}'
$$;

do $$
declare host_id uuid:=gen_random_uuid(); host_c2 uuid:=gen_random_uuid(); c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();
 teams uuid[]:='{}'; users uuid[]:='{}'; captains uuid[]:='{}'; community_id uuid; u uuid;
 e5 uuid; e7 uuid; ede uuid; ereg uuid; rid uuid; gid uuid; v_command uuid; version_before bigint;
 response jsonb; action_data jsonb; before_snapshot jsonb; frozen jsonb; actual jsonb;
 final_node text; i integer; j integer; new_after uuid;
 custom_room uuid; custom_mode text; invite text; prep uuid; first_game uuid; cancelled_game uuid;
 custom_series uuid; custom_version bigint; custom_players jsonb; snapshot_roster jsonb;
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

 update public.profiles set display_name='First name',avatar_url='https://demo.supabase.co/storage/v1/object/public/a/start.png' where id=any(users);
 update public.game_profiles set current_rank='Gold',main_roles=array['top'] where user_id=any(users);
 e5:=pg_temp.tt_make_event(host_id,c1,'SE',teams[1:2]);
 select t.graph->>'final' into strict final_node from public.competition_tournaments t where t.id=e5;
 perform pg_temp.tt_event(host_id,e5,jsonb_build_object('type','configure_match','node_id',final_node,'best_of',3));
 perform pg_temp.tt_check('P01',pg_temp.detail(host_id,e5)#>'{matches,0,room_phase}'='null'::jsonb,'Unopened');
 rid:=pg_temp.tt_open(host_id,e5,final_node);
 perform pg_temp.tt_check('P02',pg_temp.phase(host_id,e5)='OPEN','Open');
 -- PREPARING is normally transient during START. Simulate committed phase values on this fixture only.
 update public.rooms set phase_v2='PREPARING' where id=rid;
 perform pg_temp.tt_check('P03',pg_temp.phase(host_id,e5)='PREPARING','Preparing');
 update public.rooms set phase_v2='CLOSED' where id=rid;
 perform pg_temp.tt_check('P04',pg_temp.phase(host_id,e5)='CLOSED','Closed');
 update public.rooms set phase_v2='OPEN',competition_team_a_id=teams[3] where id=rid;
 perform pg_temp.tt_check('P05',pg_temp.phase(host_id,e5) is null,'Stale pairing hidden');
 update public.rooms set competition_team_a_id=teams[1] where id=rid;
 first_game:=pg_temp.tt_start(host_id,rid);
 perform pg_temp.tt_check('P06',pg_temp.phase(host_id,e5)='IN_GAME' and pg_temp.phase(users[1],e5)='IN_GAME','BTC and team');
 perform pg_temp.tt_check('P07',pg_temp.phase(users[19],e5) is null and not
  ((pg_temp.detail(users[19],e5)#>'{matches,0}') ?| array['lobby_code','assignments','players']),'Outsider');
 perform pg_temp.tt_reject('P08',users[19],format('select public.read_competition_room(%L)',rid),'NOT_ALLOWED');
 perform set_config('request.jwt.claims','{"role":"anon"}',true);
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claim.role','anon',true);
 set local role anon;
 response:=public.read_competition(e5);
 reset role;
 perform pg_temp.tt_check('P12',response#>'{matches,0,room_phase}'='null'::jsonb and
  not exists(select from jsonb_array_elements(response->'registrations') reg where reg->'roster'<>'[]'::jsonb),'Anonymous phase and roster hidden');
 response:=pg_temp.actor_query(host_id,format('select public.read_game_detail_v2(%L)',first_game));
 frozen:=response#>'{roster,players}';
 begin
  update public.competition_game_snapshots set players=players where game_id=first_game;
  raise exception 'Unexpected update';
 exception when raise_exception then
  if sqlerrm<>'TOURNAMENT_GAME_SNAPSHOT_IMMUTABLE' then raise;end if;
 end;
 perform pg_temp.tt_check('G05',not has_table_privilege('authenticated','public.competition_game_snapshots','select'),
   'Private and immutable Game metadata');
 perform pg_temp.tt_check('G01',jsonb_array_length(frozen)=10 and
  (select bool_and(x @> '{"display_name":"First name","rank":"Gold","preferred_lane":"top","avatar_url":"https://demo.supabase.co/storage/v1/object/public/a/start.png"}'
    and x ?& array['account_id','captain','snapshot_at','member_id'] and not (x ? 'lane')
    and (x->>'captain')::boolean=((x->>'account_id')::uuid=any(captains))) from jsonb_array_elements(frozen) x),'Ten actual starters only');
 update public.profiles set display_name='Final name',avatar_url='https://demo.supabase.co/storage/v1/object/public/a/final.png' where id=any(users);
 update public.game_profiles set current_rank='Diamond',main_roles=array['mid'] where user_id=any(users);
 select r.version into strict version_before from public.rooms r where r.id=rid;
 perform pg_temp.actor_query(host_id,format('select public.assign_game_v2(%L,%s,%L,%L,%L)',rid,version_before,gen_random_uuid(),first_game,'automatic'),false);
 select g.assignments into strict actual from public.series_games g where g.id=first_game;
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','result','game_id',first_game,'winner','a','confirm',true));
 perform pg_temp.tt_check('P09',pg_temp.phase(host_id,e5)='BETWEEN_GAMES','Between');
 response:=pg_temp.actor_query(host_id,format('select public.read_competition_room(%L)',rid))#>'{completed_games,0}';
 perform pg_temp.tt_check('G02',response#>'{roster,players}'=frozen and response#>'{game,assignments}'=actual
  and jsonb_array_length(actual)=10 and exists(select from jsonb_array_elements(actual) x where x->>'lane'<>'top' and x->>'hero' is not null),'Assignments independent of profile');
 gid:=pg_temp.tt_start(host_id,rid);
 perform pg_temp.tt_check('G03',pg_temp.actor_query(host_id,format('select public.read_game_detail_v2(%L)',gid))#>>'{roster,players,0,display_name}'='Final name','New start captures rename');
 select r.version into strict version_before from public.rooms r where r.id=rid;
 action_data:=jsonb_build_object('type','result','game_id',gid,'winner','a','confirm',true);
 v_command:=gen_random_uuid();
 perform pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
 perform pg_temp.tt_check('P10',pg_temp.phase(host_id,e5)='SERIES_COMPLETE','Series complete');
 select reg.historical_roster into strict before_snapshot from public.competition_registrations reg where reg.tournament_id=e5 and reg.team_id=teams[1];
 perform pg_temp.tt_check('T01',jsonb_array_length(before_snapshot)=6 and
  (select bool_and(x @> '{"display_name":"Final name","rank":"Diamond","lane":"mid","avatar_url":"https://demo.supabase.co/storage/v1/object/public/a/final.png"}'
    and x->>'snapshot_at' is not null and (x->>'account_id')::uuid=any(users[1:6])
    and (x->>'captain')::boolean=((x->>'account_id')::uuid=captains[1])) from jsonb_array_elements(before_snapshot) x),'Captain, substitutes and final profile');
 response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
 perform pg_temp.tt_check('T02',response->>'replayed'='true' and (select count(*)=6 and count(distinct a.account_id)=6
  from public.competition_achievements a where a.tournament_id=e5 and a.account_id=any(users[1:6])),'Exactly one award per eligible player');
 perform pg_temp.tt_check('T03',not exists(select from jsonb_array_elements(pg_temp.detail(users[19],e5)->'registrations') reg
   where reg->'roster'<>'[]'::jsonb),'Restricted roster');

 -- Separate fixture event for no-START forfeit and legacy read.
 e7:=pg_temp.tt_make_event(host_id,c1,'SE',teams[1:2]);
 rid:=pg_temp.tt_open(host_id,e7,final_node);
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','forfeit','loser_team_id',teams[1],'reason','Absent','confirm',true));
 perform pg_temp.tt_check('P11',pg_temp.phase(host_id,e7)='SERIES_COMPLETE'
   and pg_temp.detail(host_id,e7)#>>'{matches,0,result_type}'='FORFEIT'
   and not exists(select from public.game_roster_snapshots h where h.room_id=rid),'Forfeit without fabricated games');
 update public.competition_registrations reg set historical_roster=(select jsonb_agg(jsonb_build_object(
  'account_id',x->'account_id','captain',x->'captain')) from jsonb_array_elements(reg.historical_roster) x)
 where reg.tournament_id=e7;
 response:=pg_temp.detail(host_id,e7)#>'{registrations,0,roster,0}';
 perform pg_temp.tt_check('T04',response ?& array['account_id','captain'] and not (response ? 'rank' or response ? 'display_name'),'No backfill');
 update public.profiles set display_name='Later',avatar_url='https://demo.supabase.co/storage/v1/object/sign/a/file?token=temp' where id=any(users);
 update public.game_profiles set current_rank='Later',main_roles=array['support'] where user_id=any(users);
 perform pg_temp.tt_check('T05',public.competition_snapshot_member(users[1],true,now())->'avatar_url'='null'::jsonb,'Signed reference omitted');
 new_after:=pg_temp.tt_account(c1);
 perform pg_temp.tt_team(users[1],teams[1],jsonb_build_object('type','add_member','account_id',new_after));
 perform pg_temp.tt_check('T06',pg_temp.actor_query(host_id,format('select public.read_competition_achievements(%L)',new_after))='[]'::jsonb,'No retroactive award');
 perform pg_temp.tt_team(users[1],teams[1],jsonb_build_object('type','appoint_captain','account_id',users[2]));
 perform pg_temp.tt_team(users[2],teams[1],'{"type":"edit_team","name":"Renamed"}');
 perform pg_temp.tt_team(users[2],teams[1],'{"type":"dissolve_team","confirm_name":"Renamed"}');
 select reg into strict response from jsonb_array_elements(pg_temp.detail(host_id,e5)->'registrations') reg where reg->>'team_id'=teams[1]::text;
 perform pg_temp.tt_check('T07',response->'roster'=before_snapshot and response->>'team_name'='Acceptance Team 1'
  and response->>'captain_id'=users[1]::text,'Final roster survives rename, transfer and dissolution');
 perform pg_temp.tt_check('G04',pg_temp.actor_query(host_id,format('select public.read_game_detail_v2(%L)',first_game))#>'{roster,players}'=frozen,'Game remains unchanged');

 foreach custom_mode in array array['NORMAL','COMPETITIVE'] loop
  custom_room:=gen_random_uuid();
  response:=pg_temp.actor_query(host_id,format('select public.create_room_v2(%L,%L,%L,%s,%L,%L,%L)',
   custom_room,'Acceptance Custom '||custom_mode,custom_mode,(case when custom_mode='NORMAL' then 'null' else '1' end),'private','fun','random'));
  perform pg_temp.tt_check('CUSTOM-CREATE-'||custom_mode,response->>'room_id'=custom_room::text,'Core create returns JSONB Room identity');
  select r.invite_code into strict invite from public.rooms r where r.id=custom_room;
  for i in 1..9 loop
   perform pg_temp.actor_query(users[i],format('select to_jsonb(public.join_open_room(%L,%L))',invite,'Fixture player '||i),false);
  end loop;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  perform pg_temp.actor_query(host_id,format('select public.configure_room_v2(%L,%s,%L,%L,%L)',custom_room,custom_version,gen_random_uuid(),'fun','random'),false);
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  response:=pg_temp.actor_query(host_id,format('select public.prepare_game_v2(%L,%s,%L)',custom_room,custom_version,gen_random_uuid()));
  prep:=(response->>'preparation_id')::uuid;
  select jsonb_agg(jsonb_build_object('member_id',cp.member_id,'team',case when cp.slot<=5 then 'a' else 'b' end,'skill_mode','random') order by cp.slot)
   into custom_players from public.room_current_players cp where cp.room_id=custom_room;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  perform pg_temp.actor_query(host_id,format('select public.save_preparation_lineup_v2(%L,%s,%L,%L,%L::jsonb)',custom_room,custom_version,gen_random_uuid(),prep,custom_players),false);
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  response:=pg_temp.actor_query(host_id,format('select public.start_game_v2(%L,%s,%L,%L)',custom_room,custom_version,gen_random_uuid(),prep));
  first_game:=(response->>'game_id')::uuid;custom_series:=(response->>'series_id')::uuid;
  select jsonb_agg(to_jsonb(gp) order by gp.slot) into snapshot_roster from public.game_players gp where gp.game_id=first_game;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  perform pg_temp.actor_query(host_id,format('select public.confirm_game_result_v2(%L,%s,%L,%L,null,%L,true)',custom_room,custom_version,gen_random_uuid(),first_game,'a'),false);
  perform pg_temp.tt_check('CUSTOM-CONFIRM-'||custom_mode,exists(select from public.rooms r where r.id=custom_room and r.competition_tournament_id is null
   and r.phase_v2=(case when custom_mode='NORMAL' then 'MATCH_COMPLETE' else 'SERIES_COMPLETE' end))
   and exists(select from public.room_series s where s.id=custom_series and s.complete and s.blue_wins=1),'Ordinary Core confirm/phase unchanged');
  perform pg_temp.tt_check('CUSTOM-ROSTER-'||custom_mode,
   pg_temp.actor_query(host_id,format('select public.read_game_detail_v2(%L)',first_game))#>'{roster,players}'=snapshot_roster
   and not exists(select from public.competition_game_snapshots s where s.game_id=first_game),'Unchanged Core roster');
 end loop;
 set constraints all immediate;
 if (select count(*) from pg_temp.tt_acceptance_results)<>30 then raise exception 'Incomplete snapshot suite';end if;
end $$;
select * from pg_temp.tt_acceptance_results order by case_id;
select count(*) as assertions_passed,'PASS' as runtime_status from pg_temp.tt_acceptance_results;
rollback;
