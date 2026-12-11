-- Community event Rooms (COMMUNITY_SCOPE.md decisions 6–9). Local review only; apply after 20261210_11
-- with a separate Owner approval. Must run as postgres.
-- open_event_room creates a Room Modes v2 Room for a community event without going through
-- create_room_v2, whose organizer requirement stays unchanged. The event host becomes Room Host even
-- with platform role 'user': require_room_organizer accepts the Host of a Room linked to an event
-- (rooms.community_event_id) for that Room only. Creating normal Rooms still needs an organizer role.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regclass('public.community_events') is null then raise exception 'Apply 20261210_11 first'; end if;
end $$;

alter table public.rooms add column community_event_id uuid unique references public.community_events(id);

-- Same as 20261123_02 plus the event Room exception. Signature, owner and ACL are unchanged.
create or replace function public.require_room_organizer(p_room_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if auth.uid() is null or coalesce(auth.role(),'') <> 'authenticated' or public.huy9_is_anonymous_session()
 then raise exception 'Permanent organizer account required' using errcode='42501'; end if;
 -- Community event Room: its Host runs every Host command on that Room without a platform role.
 if p_room_id is not null and exists(select from public.rooms where id=p_room_id
   and host_user_id=auth.uid() and community_event_id is not null) then return; end if;
 -- SHARE conflicts with role assignment UPDATE, so revocation and a mutation
 -- serialize. Acquire role before Room locks on all organizer entry points.
 perform 1 from public.profiles where id=auth.uid()
   and role in ('organizer','admin') and role_approved_at is not null for share;
 if not found then raise exception 'Approved organizer role required' using errcode='42501'; end if;
 if p_room_id is not null and not exists(select from public.rooms where id=p_room_id and host_user_id=auth.uid())
 then raise exception 'Room owner required' using errcode='42501'; end if;
end $$;

-- Allowed: community owner/admin at any time; the event host and members with an RSVP from
-- 15 minutes before starts_at. The event row lock makes concurrent callers share one Room.
create function public.open_event_room(p_event_id uuid,p_command_id uuid) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.community_require_uid(); ev public.community_events; c public.communities; my_role text;
 manager boolean; registered boolean; host_member uuid; member uuid; q record; seeded integer:=0; payload jsonb;
begin
 if p_event_id is null or p_command_id is null then raise exception 'invalid_input'; end if;
 -- Lock order matches command_community: Community first, then the event.
 select * into c from public.communities where id=(select community_id from public.community_events where id=p_event_id) for update;
 if not found or c.deleted_at is not null then raise exception 'not_found'; end if;
 select * into strict ev from public.community_events where id=p_event_id for update;
 my_role:=public.community_role(c.id,me);
 manager:=coalesce(my_role in ('owner','admin'),false);
 registered:=my_role is not null and exists(select from public.community_rsvps where event_id=ev.id and user_id=me);
 if not manager and ev.host_id<>me and not registered then
  if my_role is null then raise exception 'not_member'; end if;
  raise exception 'not_registered';
 end if;
 if ev.room_id is not null then return ev.room_id; end if;
 if ev.cancelled_at is not null then raise exception 'event_closed'; end if;
 if not manager and statement_timestamp()<ev.starts_at-interval '15 minutes' then raise exception 'too_early'; end if;
 if not coalesce((select create_enabled from public.room_modes_release),false) then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
 if exists(select from public.rooms where id=p_command_id) then raise exception 'command_mismatch'; end if;

 insert into public.rooms(id,host_user_id,invite_code,room_name,best_of,visibility,play_style,allocation_mode,room_mode,
  lifecycle_contract_version,phase_v2,community_event_id)
 values(p_command_id,ev.host_id,encode(extensions.gen_random_bytes(18),'hex'),ev.name,
  case ev.format when 'bo3' then 3 when 'bo5' then 5 when 'bo7' then 7 end,'private','fun','tier',
  case when ev.format='single' then 'NORMAL' else 'COMPETITIVE' end,2,'OPEN',ev.id);
 -- Queue order: Host first, then "going" and "reserve" in RSVP order (Host not repeated).
 -- The queue holds 50 entries (guard_queue_capacity), so at most 49 registrations are seeded.
 insert into public.room_members(room_id,user_id,member_kind,display_name)
 values(p_command_id,ev.host_id,'account',left(coalesce(nullif(btrim(public.community_person(ev.host_id)->>'display_name'),''),'Chủ phòng'),40))
 returning id into host_member;
 insert into public.room_queue_entries(room_id,member_id) values(p_command_id,host_member);
 for q in select r.user_id from public.community_rsvps r where r.event_id=ev.id and r.user_id<>ev.host_id
  order by case r.kind when 'going' then 0 else 1 end,r.seq limit 49 loop
  insert into public.room_members(room_id,user_id,member_kind,display_name)
  values(p_command_id,q.user_id,'account',left(public.community_person(q.user_id)->>'display_name',40)) returning id into member;
  insert into public.room_queue_entries(room_id,member_id) values(p_command_id,member);
  seeded:=seeded+1;
 end loop;
 update public.community_events set room_id=p_command_id where id=ev.id;
 -- Recurring: create next week's event (same fields, no RSVPs) unless it already exists.
 if ev.recurring and not exists(select from public.community_events where previous_event_id=ev.id)
  and not exists(select from public.community_events where community_id=c.id and name=ev.name
   and starts_at=ev.starts_at+interval '7 days' and cancelled_at is null) then
  insert into public.community_events(community_id,name,starts_at,format,host_id,note,recurring,previous_event_id)
  values(c.id,ev.name,ev.starts_at+interval '7 days',ev.format,ev.host_id,ev.note,true,ev.id);
 end if;
 update public.communities set version=version+1 where id=c.id;
 payload:=jsonb_build_object('event_id',ev.id);
 perform public.room_v2_finish(p_command_id,p_command_id,'create',payload,jsonb_build_object('event_id',ev.id,'seeded',seeded));
 return p_command_id;
end $$;
revoke all on function public.open_event_room(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.open_event_room(uuid,uuid) to authenticated;
notify pgrst, 'reload schema';
commit;
