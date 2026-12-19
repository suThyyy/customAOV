-- Isolated review database only, AFTER migrations 14–19. All fixture writes roll back.
-- Confirm disposable DEV in the SAME SQL Editor request, as described below.
BEGIN;
-- SQL Editor: verify the selected project is disposable DEV. In the editor
-- buffer ONLY, manually add SET LOCAL competition.test_database = 'isolated';
-- immediately after BEGIN, then run the whole buffer in one request. Separate
-- SQL Editor runs may use different sessions. Never save that SET in this file.
do $$ begin
 if current_setting('competition.test_database',true) is distinct from 'isolated'
 then raise exception 'ISOLATED_DATABASE_REQUIRED';end if;
end $$;
create function pg_temp.actor_query(p_actor uuid,p_sql text, p_capture boolean default true) returns jsonb
language plpgsql as $$
declare result jsonb;
begin
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_actor,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',p_actor::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 set local role authenticated;
 if p_capture then
   execute p_sql into result;
 else
   execute p_sql;
 end if;
 reset role;
 return result;
exception when others then reset role;raise;
end $$;
create function pg_temp.event_command(p_actor uuid,p_event uuid,p_action jsonb) returns jsonb language plpgsql as $$
declare v bigint;
begin
 select version into strict v from public.competition_tournaments where id=p_event;
 return pg_temp.actor_query(p_actor,format('select public.command_competition(%L,%L::jsonb)',gen_random_uuid(),
  p_action||jsonb_build_object('tournament_id',p_event,'version',v)));
end $$;
create function pg_temp.room_command(p_actor uuid,p_room uuid,p_action jsonb) returns jsonb language plpgsql as $$
declare v bigint;
begin
 select version into strict v from public.rooms where id=p_room;
 return pg_temp.actor_query(p_actor,format('select public.command_competition_room(%L,%s,%L,%L::jsonb)',
 p_room,v,gen_random_uuid(),p_action));
end $$;
do $$
declare host uuid:=gen_random_uuid(); cid uuid:=gen_random_uuid(); teams uuid[]:='{}'; users uuid[]:='{}';
 u uuid; team uuid; event_id uuid:=gen_random_uuid(); group_event uuid:=gen_random_uuid(); rid uuid;
 captain uuid; v_node_id text; source_slot text; other_slot text; prior_team uuid; match_row record;
 i integer;j integer;v bigint; players jsonb; response jsonb; snapshot jsonb; game_id uuid; next_game uuid;
 standing jsonb; before_count integer;
begin
 insert into auth.users(id,email) values(host,host::text||'@example.invalid');
 perform public.assign_platform_role(host,'admin','isolated fixture','Tournament rework tests');
 perform pg_temp.actor_query(host,format('select to_jsonb(public.create_community(%L,%L::jsonb))',cid,
  '{"name":"Rework SQL fixtures","description":"","rules":"","join_mode":"open","moderated":false}'), false);
 for i in 1..4 loop
  team:=gen_random_uuid();teams:=array_append(teams,team);
  for j in 1..6 loop
   u:=gen_random_uuid();users:=array_append(users,u);if j=1 then captain:=u;end if;
   insert into auth.users(id,email) values(u,u::text||'@example.invalid');
   select version into v from public.communities where id=cid;
   perform pg_temp.actor_query(u,format('select public.command_community(%L,%s,%L,%L::jsonb)',cid,v,gen_random_uuid(),'{"type":"join"}'), false);
  end loop;
  insert into public.competition_teams(id,community_id,name,captain_id) values(team,cid,'Team '||i,captain);
  for j in 1..6 loop
   insert into public.competition_team_members(team_id,community_id,account_id) values(team,cid,users[(i-1)*6+j]);
  end loop;
 end loop;
 insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format,state)
 values(event_id,cid,host,'Placement and BO3','INTERNAL','SE','REGISTRATION_CLOSED');
 for i in 1..3 loop
  insert into public.competition_registrations(tournament_id,team_id,status,team_name,team_logo,submitted_by)
  values(event_id,teams[i],'approved','Team '||i,'',host);
 end loop;
 perform pg_temp.event_command(host,event_id,'{"type":"generate"}');
 for i in 1..3 loop
  perform pg_temp.event_command(host,event_id,jsonb_build_object('type','place','slot',i::text,'team_id',teams[i]));
 end loop;
 if not exists(select from public.competition_matches cm where cm.tournament_id=event_id and cm.result_type='BYE' and cm.winner_id is not null)
 then raise exception 'R01 structural BYE not resolved before Room';end if;
 select cm.* into strict match_row from public.competition_matches cm where cm.tournament_id=event_id
  and cm.team_a is not null and cm.team_b is not null and cm.result_type is null;
 v_node_id:=match_row.node_id;
 response:=pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',event_id,v_node_id));
 rid:=(response#>>'{}')::uuid;
 select key into source_slot from public.competition_tournaments t,jsonb_each_text(t.placements) where t.id=event_id and value=match_row.team_a::text;
 select key into other_slot from public.competition_tournaments t,jsonb_each_text(t.placements) where t.id=event_id and value=match_row.team_b::text;
 insert into public.competition_lineups values(rid,users[1],'a',1);
 perform pg_temp.event_command(host,event_id,jsonb_build_object('type','place','slot',source_slot,'team_id',match_row.team_b));
 if exists(select from public.competition_lineups where room_id=rid) then raise exception 'R03 stale preparation survived swap';end if;
 response:=pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',event_id,v_node_id));
 if (response#>>'{}')::uuid<>rid then raise exception 'R03 logical Room changed';end if;
 perform pg_temp.event_command(host,event_id,jsonb_build_object('type','place','slot',source_slot,'team_id',null));
 begin
  perform pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',event_id,v_node_id), false);
  raise exception 'R03 unresolved Room reused';
 exception when others then if sqlerrm<>'MATCH_NOT_READY' then raise;end if;end;
 perform pg_temp.event_command(host,event_id,jsonb_build_object('type','place','slot',source_slot,'team_id',match_row.team_b));
 perform pg_temp.event_command(host,event_id,'{"type":"generate"}');
 if not exists(select from public.rooms where id=rid and status='closed') then raise exception 'R03 regenerated Room not closed';end if;
 begin
  perform pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',event_id,v_node_id), false);
  raise exception 'R03 obsolete graph Room reused';
 exception when others then if sqlerrm<>'STALE_GRAPH' then raise;end if;end;
 for i in 1..3 loop
  perform pg_temp.event_command(host,event_id,jsonb_build_object('type','place','slot',i::text,'team_id',teams[i]));
 end loop;
 select cm.* into strict match_row from public.competition_matches cm join public.competition_tournaments t on t.id=cm.tournament_id
  where t.id=event_id and cm.graph_version=t.graph_version and cm.team_a is not null and cm.team_b is not null and cm.result_type is null;
 v_node_id:=match_row.node_id;
 response:=pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',event_id,v_node_id));
 rid:=(response#>>'{}')::uuid;
 perform pg_temp.event_command(host,event_id,jsonb_build_object('type','configure_match','node_id',v_node_id,'best_of',3));
 select cm.* into strict match_row from public.competition_matches cm where cm.tournament_id=event_id and cm.node_id=v_node_id;
 select jsonb_agg(jsonb_build_object('account_id',x.account_id,'side',x.side,'slot',x.pos)) into players from (
  select tm.account_id,case when tm.team_id=match_row.team_a then 'a' else 'b' end side,
   row_number() over(partition by tm.team_id order by tm.account_id) pos
  from public.competition_team_members tm where tm.team_id in (match_row.team_a,match_row.team_b)) x where x.pos<=5;
 perform pg_temp.room_command(host,rid,jsonb_build_object('type','lineup','players',players));
 -- Non-BTC, SQL wrapper, legacy path, direct writes, private clone.
 begin
  perform pg_temp.room_command(users[1],rid,'{"type":"start"}');raise exception 'authorization bypass';
 exception when others then if sqlerrm<>'NOT_BTC' then raise;end if;end;
 begin
  perform pg_temp.actor_query(host,format('select public.prepare_game_v2(%L,0,%L)',rid,gen_random_uuid()), false);raise exception 'generic bypass';
 exception when others then if sqlerrm<>'TOURNAMENT_OPERATION_REQUIRED' then raise;end if;end;
 begin
  perform pg_temp.actor_query(host,format('select to_jsonb(public.close_open_room(%L))',rid), false);raise exception 'legacy bypass';
 exception when others then if sqlerrm<>'TOURNAMENT_OPERATION_REQUIRED' then raise;end if;end;
 begin
  perform pg_temp.actor_query(host,format('update public.rooms set competition_tournament_id=null,competition_node_id=null where id=%L returning to_jsonb(id)',rid), false);
  raise exception 'direct write bypass';
 exception when insufficient_privilege then null;end;
 if has_function_privilege('authenticated','public.competition_core_start(uuid,bigint,uuid,uuid)','EXECUTE')
 then raise exception 'private clone exposed';end if;
 begin
  set local role service_role;
  update public.rooms set competition_tournament_id=null,competition_node_id=null where id=rid;
  reset role;raise exception 'service discriminator bypass';
 exception when others then reset role;if sqlerrm<>'TOURNAMENT_OPERATION_REQUIRED' then raise;end if;end;
 begin
  set local role anon;
  perform public.command_competition(gen_random_uuid(),'{"type":"create_tournament"}');
  reset role;raise exception 'anonymous write bypass';
 exception when insufficient_privilege then reset role;end;
 response:=pg_temp.room_command(host,rid,'{"type":"start"}');game_id:=(response->>'game_id')::uuid;
 if game_id is null then raise exception 'START response missing game_id';end if;
 begin
  set local role service_role;
  update public.series_games set winner='a' where id=game_id;
  reset role;raise exception 'direct Game mutation bypass';
 exception when others then reset role;if sqlerrm<>'TOURNAMENT_OPERATION_REQUIRED' then raise;end if;end;
 snapshot:=public.read_game_roster(game_id);
 -- Pick a non-captain starter and remove live membership during the Game.
 select (p->>'account_id')::uuid into u from jsonb_array_elements(players) p
  where (p->>'account_id')::uuid not in(select captain_id from public.competition_teams) limit 1;
 delete from public.competition_team_members where account_id=u;
 response:=pg_temp.actor_query(u,format('select public.read_competition_room(%L)',rid));
 if response->'active_game'->'roster' is distinct from snapshot then raise exception 'R05 actual snapshot changed';end if;
 if exists(select from jsonb_array_elements(response->'live_roster') p where p->>'account_id'=u::text)
 then raise exception 'R05 removed member remains eligible';end if;
 perform pg_temp.actor_query(u,format('select public.read_game_lobby_code_v2(%L)',game_id), false);
 select tm.account_id into u from public.competition_team_members tm where tm.team_id in(match_row.team_a,match_row.team_b)
  and not exists(select from jsonb_array_elements(players) p where p->>'account_id'=tm.account_id::text) limit 1;
 begin
  perform pg_temp.actor_query(u,format('select public.read_game_lobby_code_v2(%L)',game_id), false);raise exception 'reserve lobby bypass';
 exception when insufficient_privilege then null;end;
 perform pg_temp.room_command(host,rid,jsonb_build_object('type','result','game_id',game_id,'winner','a','confirm',true));
 -- R02: regenerated brackets retain historical matches. Test only the active graph.
 if not exists(select from public.competition_matches cm
  join public.competition_tournaments t on t.id=cm.tournament_id and t.graph_version=cm.graph_version
  where t.id=event_id and cm.node_id=v_node_id and cm.graph_version=match_row.graph_version
  and cm.best_of=3 and cm.score_a=1 and cm.score_b=0 and cm.finalized_at is null
  and cm.winner_id is null and cm.result_type is null)
 then raise exception 'R02 live BO score/finalization';end if;
 select jsonb_agg(jsonb_build_object('node',cm.node_id,'a',cm.team_a,'b',cm.team_b)) into response
 from public.competition_matches cm
 where cm.tournament_id=event_id and cm.graph_version=match_row.graph_version
  and cm.node_id<>v_node_id
  and (match_row.team_a in (cm.team_a,cm.team_b) or match_row.team_b in (cm.team_a,cm.team_b));
 if response is not null then
  raise exception 'R02 premature progression: graph %, current node %, unexpected matches %',match_row.graph_version,v_node_id,response;
 end if;
 -- Rebuild eligible starters after removal, preserving old actual snapshot.
 select jsonb_agg(jsonb_build_object('account_id',x.account_id,'side',x.side,'slot',x.pos)) into players from (
  select tm.account_id,case when tm.team_id=match_row.team_a then 'a' else 'b' end side,
   row_number() over(partition by tm.team_id order by tm.account_id) pos
  from public.competition_team_members tm where tm.team_id in (match_row.team_a,match_row.team_b)) x where x.pos<=5;
 perform pg_temp.room_command(host,rid,jsonb_build_object('type','lineup','players',players));
 response:=pg_temp.room_command(host,rid,'{"type":"start"}');next_game:=(response->>'game_id')::uuid;
 select count(*) into before_count from public.series_games;
 perform pg_temp.room_command(host,rid,jsonb_build_object('type','forfeit','loser_team_id',match_row.team_a,'reason','fixture','confirm',true));
 if (select count(*) from public.series_games)<>before_count then raise exception 'R04 fabricated Game';end if;
 if not exists(select from public.series_games where id=next_game and cancelled_at is not null and ended_at is not null and winner is null)
 then raise exception 'R04 active Game not cancelled';end if;
 response:=pg_temp.actor_query(host,format('select public.read_competition_room(%L)',rid));
 if response->'actual_score'<>'{"a":1,"b":0}'::jsonb or response->'official_score'->>'b'<>'2'
 then raise exception 'R04 official/actual score conflated';end if;
 if public.read_game_roster(game_id) is distinct from snapshot then raise exception 'R05 history changed';end if;
 perform public.admin_correct_game_match_id('rework-'||game_id,game_id,null,'review-'||game_id,'Isolated audited Match ID correction');
 if not exists(select from public.series_games where id=game_id and match_id='review-'||game_id and winner='a')
 then raise exception 'R06 existing Match History correction broken';end if;

 -- Persisted three-way RR cycle: points/difference/H2H all tied. Qualification waits.
 insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format,state,points_per_win)
 values(group_event,cid,host,'Persisted tie','INTERNAL','GROUP_KNOCKOUT','REGISTRATION_CLOSED',3);
 for i in 1..3 loop
  insert into public.competition_registrations(tournament_id,team_id,status,team_name,team_logo,submitted_by)
  values(group_event,teams[i],'approved','Team '||i,'',host);
 end loop;
 perform pg_temp.event_command(host,group_event,'{"type":"generate"}');
 for i in 1..3 loop
  perform pg_temp.event_command(host,group_event,jsonb_build_object('type','place','slot',i::text,'team_id',teams[i]));
 end loop;
 for match_row in select cm.* from public.competition_matches cm join public.competition_tournaments t on t.id=cm.tournament_id,
  jsonb_array_elements(t.graph->'nodes') n where t.id=group_event and cm.node_id=n->>'id' and n->>'stage'='GROUP' order by cm.node_id loop
  response:=pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',group_event,match_row.node_id));
  rid:=(response#>>'{}')::uuid;
  prior_team:=case when (match_row.team_a=teams[1] and match_row.team_b=teams[2]) or
   (match_row.team_a=teams[2] and match_row.team_b=teams[3]) then match_row.team_b else match_row.team_a end;
  perform pg_temp.room_command(host,rid,jsonb_build_object('type','forfeit','loser_team_id',prior_team,'reason','RR cycle','confirm',true));
 end loop;
 standing:=public.competition_standings(group_event,1);
 if not (standing->>'complete')::boolean or not (standing->>'unresolved')::boolean
  or exists(select from jsonb_array_elements(standing->'rows') x where (x->>'points')::int<>3 or (x->>'difference')::int<>0 or (x->>'h2h')::int<>1)
 then raise exception 'R07 persisted standings/tie incorrect: %',standing;end if;
 select version into v from public.competition_tournaments where id=group_event;
 perform pg_temp.actor_query(host,format('select to_jsonb(public.resolve_competition_tie(%L,%s,1,%L::uuid[]))',group_event,v,teams[1:3]), false);
 if (public.competition_standings(group_event,1)->>'unresolved')::boolean then raise exception 'R07 tie unresolved';end if;
 if not exists(select from public.competition_matches cm join public.competition_tournaments t on t.id=cm.tournament_id
  where t.id=group_event and cm.node_id=t.graph->>'final' and cm.team_a=teams[1] and cm.team_b=teams[2])
 then raise exception 'R07 qualified teams incorrect';end if;
 -- Four-Team persisted group: 1/2 tie on points+difference, direct H2H
 -- selects 1 above 2; 3/4 likewise. No manual fallback is necessary.
 group_event:=gen_random_uuid();
 insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format,state,points_per_win)
 values(group_event,cid,host,'Persisted H2H','INTERNAL','GROUP_KNOCKOUT','REGISTRATION_CLOSED',3);
 for i in 1..4 loop
  insert into public.competition_registrations(tournament_id,team_id,status,team_name,team_logo,submitted_by)
  values(group_event,teams[i],'approved','Team '||i,'',host);
 end loop;
 perform pg_temp.event_command(host,group_event,'{"type":"generate"}');
 for i in 1..4 loop
  perform pg_temp.event_command(host,group_event,jsonb_build_object('type','place','slot',i::text,'team_id',teams[i]));
 end loop;
 for match_row in select cm.* from public.competition_matches cm join public.competition_tournaments t on t.id=cm.tournament_id,
  jsonb_array_elements(t.graph->'nodes') n where t.id=group_event and cm.node_id=n->>'id' and n->>'stage'='GROUP' order by cm.node_id loop
  response:=pg_temp.actor_query(host,format('select to_jsonb(public.open_competition_room(%L,%L))',group_event,match_row.node_id));
  rid:=(response#>>'{}')::uuid;
  prior_team:=case when match_row.team_a=teams[1] and match_row.team_b=teams[4] then match_row.team_a else match_row.team_b end;
  perform pg_temp.room_command(host,rid,jsonb_build_object('type','forfeit','loser_team_id',prior_team,'reason','H2H fixture','confirm',true));
 end loop;
 standing:=public.competition_standings(group_event,1);
 if (standing->>'unresolved')::boolean or not (standing->>'complete')::boolean
  or standing->'rows'->0->>'team_id'<>teams[1]::text or standing->'rows'->1->>'team_id'<>teams[2]::text
  or standing->'rows'->0->>'points'<>'6' or standing->'rows'->1->>'points'<>'6'
  or standing->'rows'->0->>'difference'<>'1' or standing->'rows'->1->>'difference'<>'1'
  or standing->'rows'->0->>'h2h'<>'1' or standing->'rows'->1->>'h2h'<>'0'
 then raise exception 'R07 persisted H2H ordering incorrect: %',standing;end if;
 if not exists(select from public.competition_matches cm join public.competition_tournaments t on t.id=cm.tournament_id
  where t.id=group_event and cm.node_id=t.graph->>'final' and cm.team_a=teams[1] and cm.team_b=teams[2])
 then raise exception 'R07 automatic H2H qualification incorrect';end if;
 set constraints all immediate;
 raise notice 'Rework lifecycle, negative authorization, snapshots and persisted standings passed';
end $$;
rollback;
