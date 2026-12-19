-- Supplementary acceptance candidate: PostgreSQL 17 / Supabase SQL Editor.
-- PENDING: this file has not been executed by Codex.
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
-- Stable event-scoped fingerprint for retry effects; includes receipts' externally
-- observable version, terminal rows, Games and awards, never unrelated business data.
create function pg_temp.tt_snapshot(p_event uuid) returns jsonb language sql stable as $$
 select jsonb_build_object('event',(select to_jsonb(t) from public.competition_tournaments t where t.id=p_event),
 'matches',(select jsonb_agg(to_jsonb(cm) order by cm.node_id) from public.competition_matches cm where cm.tournament_id=p_event),
 'rooms',(select jsonb_agg(to_jsonb(r) order by r.id) from public.rooms r where r.competition_tournament_id=p_event),
 'series',(select jsonb_agg(to_jsonb(s) order by s.id) from public.room_series s join public.competition_matches cm on cm.series_id=s.id where cm.tournament_id=p_event),
 'games',(select jsonb_agg(to_jsonb(g) order by g.id) from public.series_games g join public.competition_matches cm on cm.series_id=g.series_id where cm.tournament_id=p_event),
 'revisions',(select jsonb_agg(to_jsonb(gr) order by gr.id) from public.game_result_revisions gr join public.series_games g on g.id=gr.game_id
  join public.competition_matches cm on cm.series_id=g.series_id where cm.tournament_id=p_event),
 'awards',(select jsonb_agg(to_jsonb(a) order by a.account_id) from public.competition_achievements a where a.tournament_id=p_event))
$$;

do $$
declare x record; fn oid;
begin
 for x in select * from (values
  ('create_community(uuid,jsonb)','uuid'),('command_community(uuid,integer,uuid,jsonb)','void'),
  ('command_competition(uuid,jsonb)','jsonb'),('command_competition_room(uuid,bigint,uuid,jsonb)','jsonb'),
  ('open_competition_room(uuid,text)','uuid'),('read_competition_room(uuid)','jsonb'),
  ('read_competition_achievements(uuid)','jsonb'),
  ('create_room_v2(uuid,text,text,integer,text,text,text)','jsonb'),('join_open_room(text,text)','public.room_members'),
  ('configure_room_v2(uuid,bigint,uuid,text,text)','jsonb'),('prepare_game_v2(uuid,bigint,uuid)','jsonb'),
  ('save_preparation_lineup_v2(uuid,bigint,uuid,uuid,jsonb)','jsonb'),
  ('start_game_v2(uuid,bigint,uuid,uuid)','jsonb'),('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)','jsonb'),
  ('cancel_game_v2(uuid,bigint,uuid,uuid)','jsonb'),('rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)','jsonb'),
  ('prepare_next_series_v2(uuid,bigint,uuid,boolean)','jsonb'),('read_room_state_v2(uuid)','jsonb')
 ) v(signature,result_type) loop
  fn:=to_regprocedure('public.'||x.signature);
  if fn is null or not exists(select from pg_proc p where p.oid=fn and p.prorettype=to_regtype(x.result_type))
   or not has_function_privilege('authenticated',fn,'EXECUTE')
  then raise exception 'CONTRACT-01: missing/incompatible signature, return type or grant: %',x.signature;end if;
 end loop;
 perform pg_temp.tt_check('CONTRACT-01',true,'18 RPC signatures, return types and authenticated EXECUTE grants');
end $$;

-- Main suite. No persistent object is created: only fixture rows + pg_temp helpers.
do $$
declare host_id uuid:=gen_random_uuid(); host_c2 uuid:=gen_random_uuid(); c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();
 teams uuid[]:='{}'; users uuid[]:='{}'; captains uuid[]:='{}'; community_id uuid; u uuid;
 e5 uuid; e7 uuid; ede uuid; ereg uuid; rid uuid; gid uuid; v_command uuid; version_before bigint;
 response jsonb; action_data jsonb; before_snapshot jsonb; before_awards jsonb; expected_members uuid[];
 expected_winner uuid; expected_loser uuid; m public.competition_matches; node jsonb; edge jsonb;
 target record; edge_team uuid; graph_ver integer; node_count integer; step_no integer:=0;
 final_node text; winner_side text; i integer; j integer; a_wins integer:=0; b_wins integer:=0;
 new_before uuid; new_after uuid; registration_id uuid; team_version bigint; tournament_version bigint;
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

 -- A: BO5 actual 1-0 -> official 1-3, with exact-payload retry.
 e5:=pg_temp.tt_make_event(host_id,c1,'SE',teams[1:2]);
 select t.graph->>'final' into strict final_node from public.competition_tournaments t where t.id=e5;
 perform pg_temp.tt_event(host_id,e5,jsonb_build_object('type','configure_match','node_id',final_node,'best_of',5));
 rid:=pg_temp.tt_open(host_id,e5,final_node);gid:=pg_temp.tt_start(host_id,rid);
 perform pg_temp.tt_room(host_id,rid,jsonb_build_object('type','result','game_id',gid,'winner','a','confirm',true));
 perform pg_temp.tt_check('BO5-01',exists(select from public.competition_matches cm where cm.tournament_id=e5
  and cm.node_id=final_node and cm.best_of=5 and cm.score_a=1 and cm.score_b=0 and cm.finalized_at is null),'BO5 remains live at 1-0');
 select r.version into strict version_before from public.rooms r where r.id=rid;
 v_command:=gen_random_uuid();action_data:=jsonb_build_object('type','forfeit','loser_team_id',teams[1],'reason','BO5 acceptance','confirm',true);
 response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
 response:=pg_temp.actor_query(host_id,format('select public.read_competition_room(%L)',rid));
 perform pg_temp.tt_check('BO5-02',response->'actual_score'='{"a":1,"b":0}'::jsonb
  and response->'official_score'='{"a":1,"b":3,"result_type":"FORFEIT"}'::jsonb,'Official 1-3; actual 1-0');
 perform pg_temp.tt_check('BO5-03',(select count(*)=1 and bool_and(g.id=gid and g.winner='a' and g.cancelled_at is null)
  from public.series_games g join public.competition_matches cm on cm.series_id=g.series_id where cm.tournament_id=e5)
  and (select count(*)=1 from public.game_result_revisions gr where gr.game_id=gid),'Exactly one actual Game/revision; no fabricated wins');
 before_snapshot:=pg_temp.tt_snapshot(e5);
 response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
 perform pg_temp.tt_check('BO5-04',response->>'replayed'='true' and pg_temp.tt_snapshot(e5)=before_snapshot,'Retry has no duplicate finalization/progression/award');
 perform pg_temp.tt_check('BO5-05',exists(select from public.competition_tournaments t where t.id=e5 and t.state='COMPLETED' and t.champion_team_id=teams[2]),'Forfeit final selects correct champion');

 -- B + D: BO7 uses all seven Games; membership changes before title are live.
 e7:=pg_temp.tt_make_event(host_id,c1,'SE',teams[2:3]);
 select t.graph->>'final' into strict final_node from public.competition_tournaments t where t.id=e7;
 perform pg_temp.tt_event(host_id,e7,jsonb_build_object('type','configure_match','node_id',final_node,'best_of',7));
 rid:=pg_temp.tt_open(host_id,e7,final_node);
 for i in 1..7 loop
  if i=7 then
   perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','kick_member','account_id',users[12]));
   new_before:=pg_temp.tt_account(c1);
   perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','add_member','account_id',new_before));
   select array_agg(tm.account_id order by tm.account_id) into expected_members from public.competition_team_members tm where tm.team_id=teams[2];
  end if;
  gid:=pg_temp.tt_start(host_id,rid);winner_side:=case when i%2=1 then 'a' else 'b' end;
  if winner_side='a' then a_wins:=a_wins+1;else b_wins:=b_wins+1;end if;
  select r.version into strict version_before from public.rooms r where r.id=rid;
  v_command:=gen_random_uuid();action_data:=jsonb_build_object('type','result','game_id',gid,'winner',winner_side,'confirm',true);
  response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
  perform pg_temp.tt_check('BO7-SCORE-'||i,exists(select from public.competition_matches cm where cm.tournament_id=e7 and cm.node_id=final_node
   and cm.score_a=a_wins and cm.score_b=b_wins and (cm.finalized_at is not null)=(i=7)),'Authoritative score and threshold after Game '||i);
  if i<7 then
   perform pg_temp.tt_check('BO7-OPEN-'||i,exists(select from public.competition_tournaments t where t.id=e7 and t.state='IN_PROGRESS' and t.champion_team_id is null)
    and not exists(select from public.competition_achievements a where a.tournament_id=e7),'No champion/award before four wins');
  end if;
 end loop;
 perform pg_temp.tt_check('BO7-FINAL',exists(select from public.competition_tournaments t where t.id=e7 and t.state='COMPLETED' and t.champion_team_id=teams[2])
  and (select count(*)=7 from public.series_games g join public.competition_matches cm on cm.series_id=g.series_id where cm.tournament_id=e7),'Four wins finalize once at 4-3 after seven actual Games');
 before_snapshot:=pg_temp.tt_snapshot(e7);
 response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
 perform pg_temp.tt_check('AW-A05',response->>'replayed'='true' and pg_temp.tt_snapshot(e7)=before_snapshot,'Final result retry leaves Games, awards and completion unchanged');
 select r.version into strict version_before from public.rooms r where r.id=rid;
 perform pg_temp.tt_reject('BO7-TERMINAL',host_id,format('select public.command_competition_room(%L,%s,%L,%L::jsonb)',
  rid,version_before,gen_random_uuid(),'{"type":"start"}'),'SERIES_FINALIZED');
 perform pg_temp.tt_check('AW-A01',cardinality(expected_members)=6
  and (select array_agg(a.account_id order by a.account_id) from public.competition_achievements a where a.tournament_id=e7) is not distinct from expected_members
  and not exists(select from public.competition_achievements a where a.tournament_id=e7 and a.account_id=users[12]),'Recipients exactly equal live champion members at finalization');
 select jsonb_agg(to_jsonb(a) order by a.account_id) into before_awards from public.competition_achievements a where a.tournament_id=e7;

 -- C: DE with three Teams: WB1 BYE, WB real series, WB final,
 -- LB real series eliminates Team3, LB finalist Team2 wins the single GF.
 ede:=pg_temp.tt_make_event(host_id,c1,'DE',teams[1:3]);
 -- Retain historical graph rows to ensure all following assertions scope current version.
 perform pg_temp.tt_event(host_id,ede,'{"type":"generate"}');
 for i in 1..3 loop
  perform pg_temp.tt_event(host_id,ede,jsonb_build_object('type','place','slot',i::text,'team_id',teams[i]));
 end loop;
 select t.graph_version,t.graph->>'final',jsonb_array_length(t.graph->'nodes') into strict graph_ver,final_node,node_count
 from public.competition_tournaments t where t.id=ede;
 perform pg_temp.tt_check('DE-BYE',exists(select from public.competition_matches cm where cm.tournament_id=ede and cm.graph_version=graph_ver
  and cm.result_type='BYE' and cm.winner_id=teams[1] and cm.room_id is null and cm.series_id is null),'Structural BYE resolves without Room or Game');
 loop
  select cm.* into m from public.competition_matches cm where cm.tournament_id=ede and cm.graph_version=graph_ver
   and cm.finalized_at is null and cm.team_a is not null and cm.team_b is not null
   order by case when cm.node_id=final_node then 2 when cm.node_id like '%:L%' then 1 else 0 end,cm.node_id limit 1;
  exit when not found;
  step_no:=step_no+1;
  perform pg_temp.tt_check('DE-SELF-'||step_no,m.team_a<>m.team_b and step_no<=4,'Ready match has distinct opponents; bounded real series');
  select n into strict node from public.competition_tournaments t,jsonb_array_elements(t.graph->'nodes') n where t.id=ede and n->>'id'=m.node_id;
  winner_side:=case when node->>'stage'='W' then 'a' else 'b' end;
  expected_winner:=case when winner_side='a' then m.team_a else m.team_b end;
  expected_loser:=case when winner_side='a' then m.team_b else m.team_a end;
  rid:=pg_temp.tt_open(host_id,ede,m.node_id);gid:=pg_temp.tt_start(host_id,rid);
  select r.version into strict version_before from public.rooms r where r.id=rid;
  v_command:=gen_random_uuid();action_data:=jsonb_build_object('type','result','game_id',gid,'winner',winner_side,'confirm',true);
  response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
  -- Validate persisted destinations against the confirmed winner/loser, not a
  -- simulation's chosen placement or a call to the production source resolver.
  for target in select n as graph_node,cm.team_a,cm.team_b from public.competition_tournaments t
   cross join lateral jsonb_array_elements(t.graph->'nodes') n
   join public.competition_matches cm on cm.node_id=n->>'id' and cm.tournament_id=t.id
   where t.id=ede and cm.graph_version=graph_ver loop
   for j in 0..1 loop
    edge:=target.graph_node->'sources'->j;
    if edge->>'match'=m.node_id then
     edge_team:=case when edge->>'kind'='WINNER' then expected_winner else expected_loser end;
     perform pg_temp.tt_check('DE-ROUTE-'||step_no||'-'||(target.graph_node->>'id')||'-'||j,
      (case when j=0 then target.team_a else target.team_b end) is not distinct from edge_team,'Persisted '||(edge->>'kind')||' route');
    end if;
   end loop;
  end loop;
  if node->>'stage'='L' then
   perform pg_temp.tt_check('DE-ELIMINATED',expected_loser=teams[3]
    and not exists(select from public.competition_matches cm where cm.tournament_id=ede and cm.graph_version=graph_ver
     and cm.finalized_at is null and teams[3] in(cm.team_a,cm.team_b)),'LB loser Team3 has no remaining match');
  end if;
  before_snapshot:=pg_temp.tt_snapshot(ede);
  response:=pg_temp.tt_room(host_id,rid,action_data,v_command,version_before);
  perform pg_temp.tt_check('DE-RETRY-'||step_no,response->>'replayed'='true' and pg_temp.tt_snapshot(ede)=before_snapshot,'No duplicate progression on confirmed result retry');
 end loop;
 perform pg_temp.tt_check('DE-FINAL',step_no=4 and exists(select from public.competition_tournaments t where t.id=ede
  and t.state='COMPLETED' and t.champion_team_id=teams[2] and t.graph_version=graph_ver)
  and (select count(*)=node_count and bool_and(cm.finalized_at is not null) from public.competition_matches cm where cm.tournament_id=ede and cm.graph_version=graph_ver),
  'DE3 has 2X-2 decisions, correct LB champion and no unresolved current node');
 perform pg_temp.tt_check('DE-SINGLE-GF',(select count(*)=1 from public.competition_tournaments t,jsonb_array_elements(t.graph->'nodes') n where t.id=ede and n->>'stage'='FINAL')
  and (select count(*)=4 from public.series_games g join public.competition_matches cm on cm.series_id=g.series_id where cm.tournament_id=ede and cm.graph_version=graph_ver),
  'Single Grand Final, no reset or phantom Game');

 -- D: historical award survives Add, Kick, rename and dissolve through public commands.
 new_after:=pg_temp.tt_account(c1);
 perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','add_member','account_id',new_after));
 perform pg_temp.tt_check('AW-A02',not exists(select from public.competition_achievements a where a.tournament_id=e7 and a.account_id=new_after),'New member has no past award');
 perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','kick_member','account_id',users[8]));
 response:=pg_temp.actor_query(users[8],format('select public.read_competition_achievements(%L)',users[8]));
 perform pg_temp.tt_check('AW-A03',exists(select from jsonb_array_elements(response) a where a->>'tournament_id'=e7::text),'Kicked recipient can still read historical award');
 perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','edit_team','name','Renamed acceptance Team'));
 perform pg_temp.tt_team(captains[2],teams[2],jsonb_build_object('type','dissolve_team','confirm_name','Renamed acceptance Team'));
 response:=pg_temp.actor_query(users[8],format('select public.read_competition_achievements(%L)',users[8]));
 perform pg_temp.tt_check('AW-A04',(select jsonb_agg(to_jsonb(a) order by a.account_id) from public.competition_achievements a where a.tournament_id=e7)=before_awards
  and exists(select from jsonb_array_elements(response) a where a->>'tournament_id'=e7::text and a->>'team_name'='Acceptance Team 2'),
  'Rename/dissolve preserve exact award names, dates, recipients and readable history');

 -- E: same Account in two Communities' Teams; approval and Add both atomic.
 perform pg_temp.tt_join_community(users[2],c2);
 perform pg_temp.tt_team(captains[4],teams[4],jsonb_build_object('type','add_member','account_id',users[2]));
 response:=pg_temp.tt_command(host_id,jsonb_build_object('type','create_tournament','community_id',c1,
  'name','Cross-community acceptance','scope','PUBLIC','format','SE'));
 ereg:=(response->>'tournament_id')::uuid;
 perform pg_temp.tt_event(host_id,ereg,'{"type":"publish"}');
 response:=pg_temp.tt_command(captains[1],jsonb_build_object('type','register_team','tournament_id',ereg,'team_id',teams[1]));
 perform pg_temp.tt_event(host_id,ereg,jsonb_build_object('type','review_registration','registration_id',response->>'registration_id','decision','approve'));
 response:=pg_temp.tt_command(captains[4],jsonb_build_object('type','register_team','tournament_id',ereg,'team_id',teams[4]));
 registration_id:=(response->>'registration_id')::uuid;
 select t.version into strict tournament_version from public.competition_tournaments t where t.id=ereg;
 v_command:=gen_random_uuid();
 action_data:=jsonb_build_object('type','review_registration','tournament_id',ereg,'version',tournament_version,'registration_id',registration_id,'decision','approve');
 perform pg_temp.tt_reject('REG-APPROVAL',host_id,format('select public.command_competition(%L,%L::jsonb)',v_command,action_data),'TOURNAMENT_ACCOUNT_DUPLICATE');
 perform pg_temp.tt_check('REG-APPROVAL-ATOMIC',exists(select from public.competition_registrations r where r.id=registration_id and r.status='pending')
  and (select t.version=tournament_version from public.competition_tournaments t where t.id=ereg)
  and not exists(select from public.competition_receipts r where r.actor_id=host_id and r.command_id=v_command),'Rejected approval leaves status/version/receipt unchanged');
 perform pg_temp.tt_team(captains[4],teams[4],jsonb_build_object('type','kick_member','account_id',users[2]));
 perform pg_temp.tt_event(host_id,ereg,jsonb_build_object('type','review_registration','registration_id',registration_id,'decision','approve'));
 select t.version into strict team_version from public.competition_teams t where t.id=teams[4];
 v_command:=gen_random_uuid();
 action_data:=jsonb_build_object('type','add_member','team_id',teams[4],'version',team_version,'account_id',users[2]);
 perform pg_temp.tt_reject('REG-LIVE-ADD',captains[4],format('select public.command_competition(%L,%L::jsonb)',v_command,action_data),'TOURNAMENT_ACCOUNT_DUPLICATE');
 perform pg_temp.tt_check('REG-LIVE-ATOMIC',not exists(select from public.competition_team_members tm where tm.team_id=teams[4] and tm.account_id=users[2])
  and (select t.version=team_version from public.competition_teams t where t.id=teams[4])
  and not exists(select from public.competition_receipts r where r.actor_id=captains[4] and r.command_id=v_command),'Rejected Add leaves membership/version/receipt unchanged');

 -- F: two ordinary Room modes. Actual Core calls; no Tournament adapter.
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
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  if custom_mode='NORMAL' then
   response:=pg_temp.actor_query(host_id,format('select public.rotate_normal_match_v2(%L,%s,%L,%L,%L)',custom_room,custom_version,gen_random_uuid(),first_game,'keep'));
  else
   response:=pg_temp.actor_query(host_id,format('select public.prepare_next_series_v2(%L,%s,%L,true)',custom_room,custom_version,gen_random_uuid()));
  end if;
  prep:=(response->>'preparation_id')::uuid;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  response:=pg_temp.actor_query(host_id,format('select public.start_game_v2(%L,%s,%L,%L)',custom_room,custom_version,gen_random_uuid(),prep));
  cancelled_game:=(response->>'game_id')::uuid;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  response:=pg_temp.actor_query(host_id,format('select public.cancel_game_v2(%L,%s,%L,%L)',custom_room,custom_version,gen_random_uuid(),cancelled_game));
  prep:=(response->>'preparation_id')::uuid;
  perform pg_temp.tt_check('CUSTOM-CANCEL-'||custom_mode,exists(select from public.series_games g where g.id=cancelled_game and g.cancelled_at is not null and g.winner is null)
   and exists(select from public.room_game_preparations p where p.id=prep and p.state='draft'),'Core cancel retains canceled Game and creates next draft');
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  response:=pg_temp.actor_query(host_id,format('select public.start_game_v2(%L,%s,%L,%L)',custom_room,custom_version,gen_random_uuid(),prep));
  gid:=(response->>'game_id')::uuid;
  select r.version into strict custom_version from public.rooms r where r.id=custom_room;
  perform pg_temp.actor_query(host_id,format('select public.confirm_game_result_v2(%L,%s,%L,%L,null,%L,true)',custom_room,custom_version,gen_random_uuid(),gid,'b'),false);
  response:=pg_temp.actor_query(host_id,format('select public.read_room_state_v2(%L)',custom_room));
  perform pg_temp.tt_check('CUSTOM-HISTORY-'||custom_mode,(select count(*)=3 and count(*) filter(where g.cancelled_at is not null)=1
    and count(*) filter(where g.confirmed_at is not null)=2 from public.series_games g join public.room_series s on s.id=g.series_id where s.room_id=custom_room)
   and (select jsonb_agg(to_jsonb(gp) order by gp.slot) from public.game_players gp where gp.game_id=first_game)=snapshot_roster
   and response->'room'->>'competition_tournament_id' is null,'Next match/cancel/restart preserve history and Custom Room discriminator');
 end loop;
 set constraints all immediate;
 perform pg_temp.tt_check('INTEGRITY-FINAL',true,'All deferred fixture constraints checked before result summary');
end $$;

-- Only reached when every assertion and deferred constraint passed. A failure
-- aborts the transaction; no partial PASS summary is a successful suite run.
select case_id,status,detail from pg_temp.tt_acceptance_results order by case_id;
select count(*) as assertions_passed,'PASS' as runtime_status,
 'Supplementary A-F only; concurrency NOT RUN; not all 105 acceptance cases' as coverage
from pg_temp.tt_acceptance_results;
ROLLBACK;
