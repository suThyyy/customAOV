begin;
do $$ begin if current_user<>'postgres' then raise exception 'Reviewed postgres operator required';end if;end $$;
select public.competition_assert_core(true);
-- Preserve core implementations privately; public ordinary entrypoints are guarded below.
-- Existing service-role DML grants remain for Custom Rooms. Protect both OLD
-- and NEW parents so changing a foreign key cannot detach Tournament history.
create function public.competition_child_direct_guard() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
declare row_data jsonb; room_key uuid;
begin
 if current_user<>'postgres' then
  if tg_op='TRUNCATE' then
   if exists(select from public.rooms where competition_tournament_id is not null)
   then raise exception 'TOURNAMENT_OPERATION_REQUIRED';end if;
   return null;
  end if;
  for row_data in select x from jsonb_array_elements(jsonb_build_array(
   case when tg_op<>'INSERT' then to_jsonb(old) end,case when tg_op<>'DELETE' then to_jsonb(new) end)) x loop
   room_key:=null;
   if row_data->>'room_id' is not null then room_key:=(row_data->>'room_id')::uuid;
   elsif row_data->>'series_id' is not null then
    select s.room_id into room_key from public.room_series s where s.id=(row_data->>'series_id')::uuid;
   elsif row_data->>'game_id' is not null then
    select s.room_id into room_key from public.series_games g join public.room_series s on s.id=g.series_id where g.id=(row_data->>'game_id')::uuid;
   end if;
   if exists(select from public.rooms where id=room_key and competition_tournament_id is not null)
   then raise exception 'TOURNAMENT_OPERATION_REQUIRED';end if;
  end loop;
 end if;
 if tg_op='TRUNCATE' then return null;end if;
 if tg_op='DELETE' then return old;end if;return new;
end $$;
revoke all on function public.competition_child_direct_guard() from public,anon,authenticated,service_role;
do $$ declare table_name text;begin
 foreach table_name in array array['room_members','room_queue_entries','room_current_players','room_series',
  'series_players','series_games','game_result_revisions'] loop
  execute format('create trigger competition_child_direct_guard before insert or update or delete on public.%I for each row execute function public.competition_child_direct_guard()',table_name);
 end loop;
 foreach table_name in array array['rooms','room_members','room_queue_entries','room_current_players','room_series',
  'series_players','series_games','game_result_revisions'] loop
  execute format('create trigger competition_truncate_guard before truncate on public.%I for each statement execute function public.competition_child_direct_guard()',table_name);
 end loop;
end $$;

do $$ declare body text; original text; sig text; new_name text; begin
 foreach sig in array array['start_game_v2(uuid,bigint,uuid,uuid)',
 'confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)'] loop
  new_name:=case when sig like 'start_%' then 'competition_core_start' else 'competition_core_confirm' end;
  body:=pg_get_functiondef(('public.'||sig)::regprocedure);
  original:=body;
  body:=replace(body,'FUNCTION public.'||split_part(sig,'(',1)||'(','FUNCTION public.'||new_name||'(');
  if body=original then raise exception 'CORE_CLONE_FAILED: %',sig;end if;
  execute body;
  if (select prosrc from pg_proc where oid=to_regprocedure('public.'||sig)) is distinct from
   (select prosrc from pg_proc where oid=to_regprocedure('public.'||new_name||substring(sig from position('(' in sig))))
  then raise exception 'CORE_CLONE_SOURCE_MISMATCH';end if;
 end loop;
end $$;
revoke all on function public.competition_core_start(uuid,bigint,uuid,uuid),
 public.competition_core_confirm(uuid,bigint,uuid,uuid,text,text,boolean) from public,anon,authenticated,service_role;

-- Add only a resource-scoped BTC case to the existing authorization helper.
select public.competition_patch_core('require_room_organizer(uuid)',
 ' if auth.uid() is not null and auth.role()=''authenticated'' and not public.huy9_is_anonymous_session() and exists(select from public.rooms r join public.competition_tournaments t on t.id=r.competition_tournament_id where r.id=p_room_id and t.btc_id=auth.uid()) then return; end if;');

create function public.competition_forbid_ordinary(p_room uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if exists(select from public.rooms where id=p_room and competition_tournament_id is not null)
 then raise exception 'TOURNAMENT_OPERATION_REQUIRED';end if;
end $$;
-- Gate every existing public Room mutation except Hero/Lane and Lobby ID, which
-- deliberately retain the existing authorized core behavior.
-- Explicit reviewed inventory: SQL wrappers use the guarded queue kernel.
select public.competition_patch_core('abort_series_v2(uuid,bigint,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- add_room_player_v2(uuid,bigint,uuid,text): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('assign_series_game(uuid,bigint,uuid,text,jsonb)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('cancel_game_v2(uuid,bigint,uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('close_open_room(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- close_room_v2(uuid,bigint,uuid): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('configure_room_v2(uuid,bigint,uuid,text,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('continue_open_room_queue(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('end_open_room_round(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- fill_preparation_slot_v2(uuid,bigint,uuid,uuid,integer,uuid): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('host_add_player_to_room(uuid,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('host_kick_room_member(uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('host_requeue_room_member(uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- kick_room_member_v2(uuid,bigint,uuid,uuid): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('leave_open_room(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- prepare_game_v2(uuid,bigint,uuid): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('prepare_next_open_room_round(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('prepare_next_series_v2(uuid,bigint,uuid,boolean)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('replace_open_room_player(uuid,bigint,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('requeue_room_member_v2(uuid,bigint,uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('save_open_room_lineup(uuid,bigint,jsonb)',' perform public.competition_forbid_ordinary(p_room_id);');
-- save_preparation_lineup_v2(uuid,bigint,uuid,uuid,jsonb): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('set_room_allocation_mode(uuid,bigint,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('set_room_format_v2(uuid,bigint,uuid,text,integer)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('set_room_play_style(uuid,bigint,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('set_room_visibility_v2(uuid,bigint,uuid,text)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('start_game_v2(uuid,bigint,uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('start_open_room_round(uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('start_series_game(uuid,bigint)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('swap_open_room_players(uuid,bigint,uuid,uuid)',' perform public.competition_forbid_ordinary(p_room_id);');
-- swap_preparation_players_v2(uuid,bigint,uuid,uuid,uuid,uuid): SQL SECURITY DEFINER wrapper; pinned in migration 16.
select public.competition_patch_core('upgrade_series_best_of_v2(uuid,bigint,uuid,integer)',' perform public.competition_forbid_ordinary(p_room_id);');
select public.competition_patch_core('join_open_room(text,text)',
 ' if exists(select from public.rooms where invite_code=p_invite_code and competition_tournament_id is not null) then raise exception ''TOURNAMENT_OPERATION_REQUIRED''; end if;');
select public.competition_patch_core('room_v2_queue_command(uuid,bigint,uuid,text,jsonb)',
 ' perform public.competition_forbid_ordinary(p_room);');
create function public.open_competition_room(p_tournament_id uuid,p_node_id text) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare t public.competition_tournaments;m public.competition_matches;r uuid; existing_room public.rooms;
 a jsonb;b jsonb;node jsonb;
begin
 perform public.competition_lock();t:=public.competition_btc(p_tournament_id);
 perform public.competition_progress(t.id);
 select * into m from public.competition_matches where tournament_id=t.id and node_id=p_node_id for update;
 if not found then raise exception 'NOT_FOUND';end if;
 if t.graph is null or m.graph_version<>t.graph_version then raise exception 'STALE_GRAPH';end if;
 select n into strict node from jsonb_array_elements(t.graph->'nodes') n where n->>'id'=m.node_id;
 a:=public.competition_source(t.id,node->'sources'->0);b:=public.competition_source(t.id,node->'sources'->1);
 if not (a->>'ready')::boolean or not (b->>'ready')::boolean or m.team_a is null or m.team_b is null
  or m.result_type='BYE' or m.team_a is distinct from (a->>'team')::uuid or m.team_b is distinct from (b->>'team')::uuid
 then raise exception 'MATCH_NOT_READY';end if;
 if m.room_id is not null then
  select * into strict existing_room from public.rooms where id=m.room_id for update;
  if existing_room.status<>'open' or existing_room.competition_tournament_id is distinct from t.id
   or existing_room.competition_node_id is distinct from m.node_id
   or existing_room.competition_team_a_id is distinct from m.team_a
   or existing_room.competition_team_b_id is distinct from m.team_b
  then raise exception 'STALE_MATCHUP';end if;
  if (m.finalized_at is not null and existing_room.phase_v2<>'SERIES_COMPLETE')
   or (m.finalized_at is null and existing_room.phase_v2 not in ('OPEN','PREPARING','IN_GAME','BETWEEN_GAMES'))
  then raise exception 'INVALID_PHASE';end if;
  return existing_room.id;
 end if;
 if m.finalized_at is not null then raise exception 'MATCH_NOT_READY';end if;
 r:=gen_random_uuid();
 insert into public.rooms(id,host_user_id,invite_code,room_name,best_of,visibility,play_style,allocation_mode,
  room_mode,lifecycle_contract_version,phase_v2,competition_tournament_id,competition_node_id,competition_team_a_id,competition_team_b_id)
 values(r,t.btc_id,encode(extensions.gen_random_bytes(24),'hex'),left(t.name||' · '||m.node_id,60),m.best_of,
  'private','fun','random','COMPETITIVE',2,'OPEN',t.id,m.node_id,m.team_a,m.team_b);
 update public.competition_matches set room_id=r where tournament_id=t.id and node_id=m.node_id;
 insert into public.room_members(room_id,user_id,member_kind,display_name)
 values(r,t.btc_id,'account',left(coalesce(public.community_person(t.btc_id)->>'display_name','BTC'),40));
 return r;
end $$;

create function public.command_competition_room(p_room_id uuid,p_version bigint,p_command_id uuid,p_action jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments;m public.competition_matches;r public.rooms;
 op text:=p_action->>'type'; me uuid:=public.community_require_uid(); old public.competition_receipts;
 payload jsonb:=jsonb_build_object('room_id',p_room_id,'version',p_version,'action',p_action);
 result jsonb; player jsonb; account uuid; member uuid; queue_id uuid; prep uuid; sid uuid; gid uuid;
 v_side text; pos integer;n integer; loser uuid;winner uuid;sa integer;sb integer;
begin
 perform public.competition_lock();
 select * into r from public.rooms where id=p_room_id;
 if not found or r.competition_tournament_id is null then raise exception 'NOT_TOURNAMENT_ROOM';end if;
 if r.status<>'open' then raise exception 'ROOM_CLOSED';end if;
 t:=public.competition_btc(r.competition_tournament_id);
 perform public.competition_progress(t.id);
 select cm.* into strict m from public.competition_matches cm where cm.tournament_id=t.id and cm.node_id=r.competition_node_id for update;
 select rr.* into strict r from public.rooms rr where rr.id=p_room_id for update;
 if p_command_id is null or jsonb_typeof(p_action) is distinct from 'object' then raise exception 'INVALID_INPUT';end if;
 select * into old from public.competition_receipts where actor_id=me and command_id=p_command_id;
 if found then
  if old.payload is distinct from payload then raise exception 'COMMAND_MISMATCH';end if;
  return old.result||jsonb_build_object('replayed',true);
 end if;
 if r.version is distinct from p_version then raise exception 'STALE_VERSION' using errcode='40001';end if;
 if m.finalized_at is not null or t.state='COMPLETED' then raise exception 'SERIES_FINALIZED';end if;
 if m.team_a is null or m.team_b is null then raise exception 'STALE_MATCHUP';end if;
 if t.graph is null or m.graph_version<>t.graph_version then raise exception 'STALE_GRAPH';end if;
 if r.competition_team_a_id is distinct from m.team_a or r.competition_team_b_id is distinct from m.team_b
 then raise exception 'STALE_MATCHUP';end if;
 if op='lineup' then
  if r.phase_v2='IN_GAME' then raise exception 'GAME_IN_PROGRESS';end if;
  if jsonb_typeof(p_action->'players') is distinct from 'array' or jsonb_array_length(p_action->'players')>10 then raise exception 'INVALID_LINEUP';end if;
  delete from public.competition_lineups where room_id=r.id;
  for player in select * from jsonb_array_elements(p_action->'players') loop
   account:=(player->>'account_id')::uuid;v_side:=player->>'side';pos:=(player->>'slot')::integer;
   if v_side is null or v_side not in ('a','b') or not exists(select from public.competition_team_members
    where account_id=account and team_id=case v_side when 'a' then m.team_a else m.team_b end)
   then raise exception 'INELIGIBLE_STARTER';end if;
   insert into public.competition_lineups values(r.id,account,v_side,pos);
  end loop;
  update public.rooms set version=version+1 where id=r.id;
 elsif op='start' then
  if r.phase_v2 not in ('OPEN','BETWEEN_GAMES','PREPARING') then raise exception 'INVALID_PHASE';end if;
  if (select count(*) from jsonb_each(t.placements))<>(t.graph->>'count')::integer then raise exception 'PLACEMENTS_INCOMPLETE';end if;
  if (select count(*) from public.competition_lineups where room_id=r.id)<>10
   or exists(select from public.competition_lineups l where l.room_id=r.id and not exists(select from public.competition_team_members tm
    where tm.account_id=l.account_id and tm.team_id=case l.side when 'a' then m.team_a else m.team_b end))
  then raise exception 'ELIGIBLE_5V5_REQUIRED';end if;
  -- Core needs selected membership rows, but no waiting queue operation is exposed.
  update public.room_game_preparations set state='discarded' where room_id=r.id and state='draft';
  delete from public.room_current_players where room_id=r.id;
  update public.room_queue_entries set status='removed' where room_id=r.id and status in ('selected','waiting');
  sid:=m.series_id;
  select coalesce(max(game_no)+1,1) into n from public.series_games where series_id=sid;
  insert into public.room_game_preparations(room_id,series_id,planned_game_no) values(r.id,sid,n) returning id into prep;
  update public.rooms set current_round_no=greatest(current_round_no,1),current_round_state='preparing',phase_v2='PREPARING',best_of=m.best_of where id=r.id;
  for player in select to_jsonb(l) from public.competition_lineups l where l.room_id=r.id order by l.side,l.slot loop
   account:=(player->>'account_id')::uuid;v_side:=player->>'side';pos:=(player->>'slot')::integer;
   insert into public.room_members(room_id,user_id,member_kind,display_name,status)
    values(r.id,account,'account',left(coalesce(public.community_person(account)->>'display_name','Player'),40),'active')
    on conflict(room_id,user_id) do update set status='active' returning id into member;
   insert into public.room_queue_entries(room_id,member_id,status,selected_round_no) values(r.id,member,'selected',1) returning id into queue_id;
   insert into public.room_current_players(room_id,round_no,member_id,queue_entry_id,slot,team,skill_mode,preparation_id)
    values(r.id,1,member,queue_id,pos+case v_side when 'a' then 0 else 5 end,v_side,'random',prep);
  end loop;
  select version into r.version from public.rooms where id=r.id;
  result:=public.competition_core_start(r.id,r.version,p_command_id,prep);
  if result->>'series_id' is null or result->>'game_id' is null or result->>'version' is null then raise exception 'CORE_RESPONSE_MISMATCH';end if;
  update public.competition_matches set series_id=(result->>'series_id')::uuid where tournament_id=t.id and node_id=m.node_id;
  update public.competition_tournaments set locked_at=coalesce(locked_at,statement_timestamp()),state='IN_PROGRESS',version=version+1 where id=t.id;
 elsif op='result' then
  result:=public.competition_core_confirm(r.id,r.version,p_command_id,(p_action->>'game_id')::uuid,p_action->>'match_id',p_action->>'winner',(p_action->>'confirm')::boolean);
  select blue_wins,red_wins into sa,sb from public.room_series where id=m.series_id;
  update public.competition_matches set score_a=sa,score_b=sb where tournament_id=t.id and node_id=m.node_id;
  if greatest(sa,sb)>=m.best_of/2+1 then
   winner:=case when sa>sb then m.team_a else m.team_b end;loser:=case when sa>sb then m.team_b else m.team_a end;
   update public.competition_matches set result_type='PLAYED',winner_id=winner,loser_id=loser,score_a=sa,score_b=sb,
    finalized_at=statement_timestamp(),actor_id=me where tournament_id=t.id and node_id=m.node_id;
  end if;
 elsif op='forfeit' then
  if r.phase_v2 not in ('OPEN','PREPARING','IN_GAME','BETWEEN_GAMES') then raise exception 'INVALID_PHASE';end if;
  if coalesce(length(btrim(p_action->>'reason')),0)=0 or (p_action->>'confirm')::boolean is distinct from true then raise exception 'FORFEIT_CONFIRMATION_REQUIRED';end if;
  if (select count(*) from jsonb_each(t.placements))<>(t.graph->>'count')::integer then raise exception 'PLACEMENTS_INCOMPLETE';end if;
  loser:=(p_action->>'loser_team_id')::uuid;
  if loser is null or loser not in (m.team_a,m.team_b) then raise exception 'INVALID_LOSER';end if;
  winner:=case when loser=m.team_a then m.team_b else m.team_a end;
  perform 1 from public.series_games g where g.series_id=m.series_id and g.ended_at is null order by g.id for update;
  select count(*) into n from public.series_games g where g.series_id=m.series_id and g.ended_at is null;
  if n <> (case when r.phase_v2 = 'IN_GAME' then 1 else 0 end) then raise exception 'INVALID_GAME_STATE';end if;
  select count(*) filter(where g.winner='a'),count(*) filter(where g.winner='b') into sa,sb
   from public.series_games g where g.series_id=m.series_id and g.ended_at is not null and g.cancelled_at is null;
  if loser=m.team_a then sb:=m.best_of/2+1;else sa:=m.best_of/2+1;end if;
  -- Same canceled Game representation as cancel_game_v2; unlike a resumable
  -- cancellation, terminal Forfeit creates no next preparation (including Game7).
  update public.series_games set ended_at=statement_timestamp(),cancelled_at=statement_timestamp() where series_id=m.series_id and ended_at is null;
  update public.room_series set complete=true,aborted=true where id=m.series_id;
  update public.room_game_preparations set state='discarded' where room_id=r.id and state='draft';
  delete from public.room_current_players cp where cp.room_id=r.id;
  delete from public.competition_lineups l where l.room_id=r.id;
  update public.room_queue_entries set status='removed',selected_round_no=null where room_id=r.id and status in ('selected','waiting');
  update public.rooms set phase_v2='SERIES_COMPLETE',current_round_state='ended',version=version+1 where id=r.id;
  update public.competition_matches set result_type='FORFEIT',winner_id=winner,loser_id=loser,score_a=sa,score_b=sb,
   reason=btrim(p_action->>'reason'),actor_id=me,finalized_at=statement_timestamp() where tournament_id=t.id and node_id=m.node_id;
  update public.competition_tournaments set locked_at=coalesce(locked_at,statement_timestamp()),state='IN_PROGRESS',version=version+1 where id=t.id;
 else raise exception 'UNKNOWN_ROOM_COMMAND';end if;
 -- Stale starters are removed for the next preparation, never from Game snapshots.
 if op in ('result','forfeit') then
  delete from public.competition_lineups l where l.room_id=r.id and not exists(select from public.competition_team_members tm
   where tm.account_id=l.account_id and tm.team_id=case l.side when 'a' then m.team_a else m.team_b end);
  perform public.competition_progress(t.id);
 end if;
 select jsonb_build_object('room_id',r.id,'version',version,'game_id',result->>'game_id') into result from public.rooms where id=r.id;
 insert into public.competition_receipts values(me,p_command_id,payload,result,statement_timestamp());
 return result||jsonb_build_object('replayed',false);
end $$;
revoke all on function public.competition_forbid_ordinary(uuid),public.open_competition_room(uuid,text),
 public.command_competition_room(uuid,bigint,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.open_competition_room(uuid,text),public.command_competition_room(uuid,bigint,uuid,jsonb) to authenticated;

create function public.competition_result_immutable() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.result_type in ('PLAYED','FORFEIT') and (tg_op='DELETE' or new is distinct from old) then
  raise exception 'TOURNAMENT_RESULT_IMMUTABLE';
 end if;
 if tg_op='DELETE' then return old;end if;return new;
end $$;
create trigger competition_result_immutable before update or delete on public.competition_matches
 for each row execute function public.competition_result_immutable();
create function public.competition_game_immutable() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.ended_at is not null and exists(select from public.room_series s join public.rooms r on r.id=s.room_id
  where s.id=old.series_id and r.competition_tournament_id is not null)
  -- Existing guard_finalized_game_v2 still enforces the audited admin-only
  -- Match ID correction. Permit that field here, never result/stat changes.
  and (tg_op='DELETE' or (to_jsonb(new)-'match_id'-'loser') is distinct from (to_jsonb(old)-'match_id'-'loser'))
 then raise exception 'TOURNAMENT_RESULT_IMMUTABLE';end if;
 if tg_op='DELETE' then return old;end if;return new;
end $$;
create trigger competition_game_immutable before update or delete on public.series_games
 for each row execute function public.competition_game_immutable();
revoke all on function public.competition_result_immutable(),public.competition_game_immutable() from public,anon,authenticated,service_role;
commit;
