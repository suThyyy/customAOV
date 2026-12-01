begin;
create function public.room_v2_prepare(p_room uuid,p_keep boolean,p_series uuid default null) returns uuid
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; prep uuid; last_game uuid; target_round integer; q record; n integer:=0; entry_id uuid;
begin
 select * into strict r from public.rooms where id=p_room for update;
 select g.id into last_game from public.series_games g join public.room_series s on s.id=g.series_id
  where s.room_id=p_room order by s.round_no desc,g.game_no desc limit 1;
 target_round:=r.current_round_no+case when p_series is null then 1 else 0 end;
 insert into public.room_game_preparations(room_id,series_id,completed_game_id,planned_game_no)
 values(p_room,p_series,last_game,case when p_series is null then 1 else
  (select coalesce(max(game_no),0)+1 from public.series_games where series_id=p_series) end) returning id into prep;
 delete from public.room_current_players where room_id=p_room;
 if p_keep then
  for q in select p.* from public.game_players p join public.room_members m on m.id=p.member_id
   where p.game_id=last_game and m.room_id=p_room and m.status='active' order by p.slot loop
   select id into entry_id from public.room_queue_entries where room_id=p_room and member_id=q.member_id and status in ('waiting','selected');
   if entry_id is null then
    insert into public.room_queue_entries(room_id,member_id,status,selected_round_no)
    values(p_room,q.member_id,'selected',target_round) returning id into entry_id;
   else
    update public.room_queue_entries set status='selected',selected_round_no=target_round where id=entry_id;
   end if;
   insert into public.room_current_players(room_id,round_no,member_id,queue_entry_id,slot,team,skill_mode,skill_value,skill_score,preparation_id)
   values(p_room,target_round,q.member_id,entry_id,q.slot,q.team,q.skill_mode,q.skill_value,q.skill_score,prep);
  end loop;
 else
  update public.room_queue_entries set status='played' where room_id=p_room and status='selected';
  for q in select e.* from public.room_queue_entries e join public.room_members m on m.id=e.member_id
   where e.room_id=p_room and e.status='waiting' and m.status='active' order by e.queue_seq limit 10 for update of e loop
   n:=n+1;
   update public.room_queue_entries set status='selected',selected_round_no=target_round where id=q.id;
   insert into public.room_current_players(room_id,round_no,member_id,queue_entry_id,slot,preparation_id)
   values(p_room,target_round,q.member_id,q.id,n,prep);
  end loop;
 end if;
 update public.rooms set current_round_no=target_round,current_round_state='preparing',phase_v2='PREPARING' where id=p_room;
 return prep;
end $$;

create function public.room_v2_queue_command(p_room uuid,p_version bigint,p_command uuid,p_action text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; prep uuid; s uuid; x public.room_current_players;
 y public.room_current_players; waiting public.room_queue_entries; member public.room_members; item record; first_id uuid; second_id uuid;
begin
 payload:=p_payload||jsonb_build_object('version',p_version);
 result:=public.room_v2_receipt(p_room,p_command,p_action,payload);
 if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room,p_version);
 if p_action='prepare' then
  if r.phase_v2 not in ('OPEN','BETWEEN_GAMES','SERIES_COMPLETE') then raise exception 'INVALID_PHASE'; end if;
  select id into s from public.room_series where room_id=p_room and not complete;
  prep:=public.room_v2_prepare(p_room,r.phase_v2='BETWEEN_GAMES',s);
 elsif p_action='add' then
  if coalesce(length(btrim(p_payload->>'name')),0) not between 1 and 40 then raise exception 'Invalid display name'; end if;
  insert into public.room_members(room_id,member_kind,display_name) values(p_room,'guest',btrim(p_payload->>'name')) returning * into member;
  insert into public.room_queue_entries(room_id,member_id) values(p_room,member.id);
 elsif p_action='close' then
  if exists(select from public.room_series where room_id=p_room and not complete) then raise exception 'Finish active series before closing'; end if;
  update public.rooms set status='closed',phase_v2='CLOSED',closed_at=statement_timestamp() where id=p_room;
  update public.room_game_preparations set state='discarded' where room_id=p_room and state='draft';
 elsif p_action='kick' then
  first_id:=(p_payload->>'member_id')::uuid;
  select * into strict member from public.room_members where id=first_id and room_id=p_room and status='active' for update;
  if member.user_id=r.host_user_id then raise exception 'The Room Host cannot kick themselves'; end if;
  update public.room_members set status='kicked',left_at=statement_timestamp() where id=first_id;
  update public.room_queue_entries set status='removed' where room_id=p_room and member_id=first_id and status in ('waiting','selected');
  if r.phase_v2='PREPARING' then delete from public.room_current_players where room_id=p_room and member_id=first_id; end if;
 else
  prep:=(p_payload->>'preparation_id')::uuid;
  if r.phase_v2<>'PREPARING' or not exists(select from public.room_game_preparations where id=prep and room_id=p_room and state='draft') then
   raise exception 'INVALID_PREPARATION';
  end if;
  if p_action='lineup' then
   if jsonb_typeof(p_payload->'players') is distinct from 'array' or jsonb_array_length(p_payload->'players')<>10
    or (select count(*) from public.room_current_players where room_id=p_room)<>10 then raise exception 'Exactly ten selected players required'; end if;
   if (select count(distinct z->>'member_id') from jsonb_array_elements(p_payload->'players') z)<>10
    or (select count(*) from jsonb_array_elements(p_payload->'players') z where z->>'team'='a')<>5
    or (select count(*) from jsonb_array_elements(p_payload->'players') z where z->>'team'='b')<>5 then raise exception 'Teams must be 5v5'; end if;
   for item in select * from jsonb_to_recordset(p_payload->'players') z(member_id uuid,team text,skill_mode text,skill_value text,skill_score numeric) loop
    if item.skill_mode is distinct from r.allocation_mode or (item.skill_mode<>'random' and
     (coalesce(length(btrim(item.skill_value)),0)=0 or item.skill_score is null or item.skill_score<=0 or item.skill_score>=100000)) then raise exception 'Invalid skill values'; end if;
    update public.room_current_players set team=item.team,skill_mode=item.skill_mode,
     skill_value=case when item.skill_mode='random' then null else item.skill_value end,
     skill_score=case when item.skill_mode='random' then null else item.skill_score end
     where room_id=p_room and member_id=item.member_id and preparation_id=prep;
    if not found then raise exception 'Selected player not found'; end if;
   end loop;
  elsif p_action='swap' then
   first_id:=(p_payload->>'first')::uuid; second_id:=(p_payload->>'second')::uuid;
   if first_id=second_id then raise exception 'Two different players required'; end if;
   select * into strict x from public.room_current_players where room_id=p_room and member_id=first_id for update;
   if not exists(select from public.room_members where id=first_id and status='active') then raise exception 'Active membership required'; end if;
   select * into y from public.room_current_players where room_id=p_room and member_id=second_id for update;
   if found then
    if not exists(select from public.room_members where id=second_id and status='active') then raise exception 'Active membership required'; end if;
    delete from public.room_current_players where room_id=p_room and member_id in (first_id,second_id);
    select y.slot,x.slot,y.team,x.team into x.slot,y.slot,x.team,y.team;
    insert into public.room_current_players select x.*;
    insert into public.room_current_players select y.*;
   else
    select e.* into strict waiting from public.room_queue_entries e join public.room_members m on m.id=e.member_id
     where e.room_id=p_room and e.member_id=second_id and e.status='waiting' and m.status='active' for update of e;
    update public.room_queue_entries set status='removed' where id=x.queue_entry_id;
    update public.room_queue_entries set status='selected',selected_round_no=r.current_round_no where id=waiting.id;
    update public.room_current_players set member_id=second_id,queue_entry_id=waiting.id,
     skill_mode=case when r.allocation_mode='random' then 'random' end,skill_value=null,skill_score=null,ready_state='pending'
     where room_id=p_room and member_id=first_id;
    insert into public.room_queue_entries(room_id,member_id) values(p_room,first_id);
   end if;
  elsif p_action='fill' then
   if (p_payload->>'slot')::integer not between 1 and 10 or exists(select from public.room_current_players where room_id=p_room and slot=(p_payload->>'slot')::integer) then raise exception 'Vacant slot required'; end if;
   select e.* into strict waiting from public.room_queue_entries e join public.room_members m on m.id=e.member_id
    where e.room_id=p_room and e.member_id=(p_payload->>'member_id')::uuid and e.status='waiting' and m.status='active' for update of e;
   update public.room_queue_entries set status='selected',selected_round_no=r.current_round_no where id=waiting.id;
   insert into public.room_current_players(room_id,round_no,member_id,queue_entry_id,slot,preparation_id)
    values(p_room,r.current_round_no,waiting.member_id,waiting.id,(p_payload->>'slot')::integer,prep);
  else raise exception 'Unknown command'; end if;
 end if;
 return public.room_v2_finish(p_room,p_command,p_action,payload,jsonb_build_object('preparation_id',prep));
end $$;

create function public.prepare_game_v2(p_room_id uuid,p_version bigint,p_command_id uuid) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'prepare','{}') $$;
create function public.add_room_player_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_display_name text) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'add',jsonb_build_object('name',p_display_name)) $$;
create function public.close_room_v2(p_room_id uuid,p_version bigint,p_command_id uuid) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'close','{}') $$;
create function public.kick_room_member_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_member_id uuid) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'kick',jsonb_build_object('member_id',p_member_id)) $$;
create function public.save_preparation_lineup_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_preparation_id uuid,p_players jsonb) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'lineup',jsonb_build_object('preparation_id',p_preparation_id,'players',p_players)) $$;
create function public.swap_preparation_players_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_preparation_id uuid,p_first uuid,p_second uuid) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'swap',jsonb_build_object('preparation_id',p_preparation_id,'first',p_first,'second',p_second)) $$;
create function public.fill_preparation_slot_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_preparation_id uuid,p_slot integer,p_member_id uuid) returns jsonb language sql security definer set search_path=pg_catalog,public as $$
 select public.room_v2_queue_command(p_room_id,p_version,p_command_id,'fill',jsonb_build_object('preparation_id',p_preparation_id,'slot',p_slot,'member_id',p_member_id)) $$;
revoke all on function public.room_v2_prepare(uuid,boolean,uuid),public.room_v2_queue_command(uuid,bigint,uuid,text,jsonb) from public,anon,authenticated,service_role;
do $$ declare sig text; begin
 foreach sig in array array['prepare_game_v2(uuid,bigint,uuid)','add_room_player_v2(uuid,bigint,uuid,text)',
 'close_room_v2(uuid,bigint,uuid)','kick_room_member_v2(uuid,bigint,uuid,uuid)',
 'save_preparation_lineup_v2(uuid,bigint,uuid,uuid,jsonb)','swap_preparation_players_v2(uuid,bigint,uuid,uuid,uuid,uuid)',
 'fill_preparation_slot_v2(uuid,bigint,uuid,uuid,integer,uuid)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
  execute 'grant execute on function public.'||sig||' to authenticated';
 end loop;
end $$;
commit;
