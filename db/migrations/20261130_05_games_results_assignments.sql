begin;
create function public.create_room_v2(p_command_id uuid,p_name text,p_room_mode text default 'NORMAL',p_best_of integer default null,
 p_visibility text default 'private',p_style text default 'fun',p_mode text default 'random') returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare payload jsonb; result jsonb;
begin
 perform public.require_room_organizer(null);
 if not coalesce((select create_enabled from public.room_modes_release),false) then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
 payload:=jsonb_build_object('name',btrim(p_name),'room_mode',p_room_mode,'best_of',p_best_of,'visibility',p_visibility,'style',p_style,'mode',p_mode);
 if exists(select from public.rooms where id=p_command_id) then
  result:=public.room_v2_receipt(p_command_id,p_command_id,'create',payload);
  if result is null then raise exception 'COMMAND_PAYLOAD_MISMATCH'; end if;
  return result;
 end if;
 if p_command_id is null or coalesce(length(btrim(p_name)),0) not between 3 and 60
  or p_room_mode is null or p_room_mode not in ('NORMAL','COMPETITIVE')
  or p_visibility is null or p_visibility not in ('public','private') or p_style is null or p_style not in ('fun','tryhard')
  or p_mode is null or p_mode not in ('random','tier','rank')
  or (p_room_mode='NORMAL' and p_best_of is not null)
  or (p_room_mode='COMPETITIVE' and (p_best_of is null or p_best_of not in (1,3,5,7))) then raise exception 'Invalid Room configuration'; end if;
 -- Advisory lock serializes duplicate create commands before the Room row exists.
 perform pg_advisory_xact_lock(hashtextextended(p_command_id::text,0));
 if exists(select from public.rooms where id=p_command_id) then
  result:=public.room_v2_receipt(p_command_id,p_command_id,'create',payload);
  if result is null then raise exception 'COMMAND_PAYLOAD_MISMATCH'; end if;
  return result;
 end if;
 insert into public.rooms(id,host_user_id,invite_code,room_name,best_of,visibility,play_style,allocation_mode,room_mode,lifecycle_contract_version,phase_v2)
 values(p_command_id,auth.uid(),encode(extensions.gen_random_bytes(18),'hex'),btrim(p_name),p_best_of,p_visibility,p_style,p_mode,p_room_mode,2,'OPEN');
 return public.room_v2_finish(p_command_id,p_command_id,'create',payload);
end $$;

create function public.start_game_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_preparation_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; prep public.room_game_preparations; s public.room_series; g public.series_games; payload jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version,'preparation_id',p_preparation_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'start',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select * into prep from public.room_game_preparations where id=p_preparation_id and room_id=r.id and state='draft' for update;
 if not found or r.phase_v2<>'PREPARING' then raise exception 'INVALID_PREPARATION'; end if;
 if (select count(*) from public.room_current_players where room_id=r.id)<>10
  or (select count(*) from public.room_current_players where room_id=r.id and team='a')<>5
  or (select count(*) from public.room_current_players where room_id=r.id and team='b')<>5
  or exists(select from public.room_current_players p join public.room_members m on m.id=p.member_id
   join public.room_queue_entries q on q.id=p.queue_entry_id where p.room_id=r.id and
   (p.preparation_id is distinct from prep.id or m.status<>'active' or q.status<>'selected'
    or p.skill_mode is distinct from r.allocation_mode or (p.skill_mode<>'random' and p.skill_score is null))) then
  raise exception 'Save a complete active 5v5 lineup before Start';
 end if;
 if prep.series_id is null then
  insert into public.room_series(room_id,round_no,best_of,rules_version)
  values(r.id,r.current_round_no,coalesce(r.best_of,1),2) returning * into s;
 else
  select * into strict s from public.room_series where id=prep.series_id and room_id=r.id for update;
  if s.complete or s.rules_version<>2 then raise exception 'Series is complete or incompatible'; end if;
 end if;
 if prep.planned_game_no<>coalesce((select max(game_no)+1 from public.series_games where series_id=s.id),1)
  or exists(select from public.series_games where series_id=s.id and ended_at is null) then raise exception 'Game in progress or wrong number'; end if;
 insert into public.series_games(series_id,game_no) values(s.id,prep.planned_game_no) returning * into g;
 insert into public.game_roster_snapshots(game_id,room_id,snapshot_origin,source_version) values(g.id,r.id,'game_start_v2',2);
 insert into public.game_players(game_id,member_id,display_name,slot,team,skill_mode,skill_value,skill_score)
 select g.id,p.member_id,m.display_name,p.slot,p.team,p.skill_mode,p.skill_value,p.skill_score
 from public.room_current_players p join public.room_members m on m.id=p.member_id where p.room_id=r.id;
 update public.game_roster_snapshots set sealed=true where game_id=g.id;
 update public.room_game_preparations set state='consumed',series_id=s.id where id=prep.id;
 update public.rooms set phase_v2='IN_GAME',current_round_state='active' where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'start',payload,jsonb_build_object('game_id',g.id,'series_id',s.id));
end $$;

create function public.assign_game_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid,p_mode text,p_players jsonb default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; g public.series_games; payload jsonb; v_assignments jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id,'mode',p_mode,'players',p_players);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'assign',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select games.* into g from public.series_games games join public.room_series s on s.id=games.series_id where games.id=p_game_id and s.room_id=r.id for update of games;
 if not found or g.ended_at is not null or r.phase_v2<>'IN_GAME' then raise exception 'RESULT_FINALIZED_OR_INVALID_GAME'; end if;
 if p_mode='automatic' then
  if g.auto_generated then raise exception 'Already generated'; end if;
  with players as (select member_id,team,row_number() over(partition by team order by random()) pos from public.game_players where game_id=g.id),
   heroes as (select team,hero,row_number() over(partition by team order by random()) pos from public.series_hero_catalog cross join (values ('a'),('b')) t(team))
   select jsonb_agg(jsonb_build_object('member_id',member_id,'hero',hero,'lane',(array['top','jungle','mid','adc','support'])[players.pos::integer]))
   into v_assignments from players join heroes using(team,pos);
 elsif p_mode='manual' then
  if jsonb_typeof(p_players) is distinct from 'array' then raise exception 'Assignment array required'; end if;
  select coalesce(jsonb_agg(to_jsonb(z)),'[]') into v_assignments from jsonb_to_recordset(p_players) z(member_id uuid,hero text,lane text);
 else raise exception 'Invalid assignment mode'; end if;
 if exists(select from jsonb_to_recordset(v_assignments) z(member_id uuid,hero text,lane text)
  left join public.game_players p on p.game_id=g.id and p.member_id=z.member_id where p.member_id is null
   or (z.hero is not null and not exists(select from public.series_hero_catalog h where h.hero=z.hero))
   or (z.lane is not null and z.lane not in ('top','jungle','mid','adc','support')))
  or exists(select from jsonb_to_recordset(v_assignments) z(member_id uuid) group by member_id having count(*)>1)
  or exists(select from jsonb_to_recordset(v_assignments) z(member_id uuid,hero text,lane text)
   join public.game_players p on p.game_id=g.id and p.member_id=z.member_id group by p.team
   having count(hero)<>count(distinct hero) or count(lane)<>count(distinct lane)) then raise exception 'Invalid or duplicate assignment'; end if;
 update public.series_games set assignments=v_assignments,assignment_mode=p_mode,auto_generated=auto_generated or p_mode='automatic' where id=g.id;
 return public.room_v2_finish(r.id,p_command_id,'assign',payload,jsonb_build_object('game_id',g.id));
end $$;

create function public.confirm_game_result_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid,p_match_id text,p_winner text,p_confirm boolean) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; g public.series_games; s public.room_series; payload jsonb; result jsonb; blue integer; red integer; finished boolean;
begin
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id,'match_id',btrim(p_match_id),'winner',p_winner,'confirm',p_confirm);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'confirm',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select games.* into g from public.series_games games join public.room_series series on series.id=games.series_id where games.id=p_game_id and series.room_id=r.id for update of games;
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 if g.ended_at is not null then raise exception 'RESULT_FINALIZED'; end if;
 if r.phase_v2<>'IN_GAME' or p_confirm is not true or coalesce(length(btrim(p_match_id)),0) not between 1 and 128 or coalesce(p_winner,'') not in ('a','b') then raise exception 'Confirmed Match ID and winner required'; end if;
 if jsonb_array_length(g.assignments) not in (0,10) or exists(select from jsonb_array_elements(g.assignments) a where a->>'hero' is null or a->>'lane' is null) then raise exception 'Complete assignments first'; end if;
 select * into strict s from public.room_series where id=g.series_id and not complete for update;
 update public.series_games set match_id=btrim(p_match_id),winner=p_winner,ended_at=statement_timestamp(),confirmed_at=statement_timestamp(),confirmed_by=auth.uid() where id=g.id;
 insert into public.game_result_revisions(game_id,match_id,winner,reporter) values(g.id,btrim(p_match_id),p_winner,auth.uid());
 select count(*) filter(where winner='a'),count(*) filter(where winner='b') into blue,red from public.series_games where series_id=s.id and ended_at is not null;
 finished:=greatest(blue,red)>=s.best_of/2+1;
 update public.room_series set blue_wins=blue,red_wins=red,complete=finished where id=s.id;
 update public.rooms set phase_v2=case when not finished then 'BETWEEN_GAMES' when room_mode='NORMAL' then 'MATCH_COMPLETE' else 'SERIES_COMPLETE' end,
  current_round_state=case when finished then 'ended' else 'active' end where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'confirm',payload,jsonb_build_object('game_id',g.id,'series_id',s.id));
end $$;

create function public.guard_finalized_game_v2() returns trigger language plpgsql set search_path=pg_catalog,public as $$
begin
 if coalesce((select results_locked from public.room_modes_release),false) then
  if tg_op='DELETE' or new.id<>old.id or new.series_id<>old.series_id or new.game_no<>old.game_no or new.started_at<>old.started_at
   or (old.ended_at is not null and new is distinct from old) then raise exception 'RESULT_FINALIZED_OR_GAME_IDENTITY_IMMUTABLE'; end if;
 end if;
 return new;
end $$;
create trigger finalized_game_guard before update or delete on public.series_games for each row execute function public.guard_finalized_game_v2();
revoke all on function public.guard_finalized_game_v2() from public,anon,authenticated,service_role;
do $$ declare sig text; begin
 foreach sig in array array['create_room_v2(uuid,text,text,integer,text,text,text)','start_game_v2(uuid,bigint,uuid,uuid)',
 'assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)','confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
  execute 'grant execute on function public.'||sig||' to authenticated';
 end loop;
end $$;
commit;
