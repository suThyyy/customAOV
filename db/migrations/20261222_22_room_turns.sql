-- After 21. Ordinary Room only. Preserve next_series(false) as full replacement.
begin;
create function public.rotate_series_fifo_v2(p_room_id uuid,p_version bigint,p_command_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb:=jsonb_build_object('version',p_version); result jsonb; prep uuid; last_id uuid;
begin
 perform public.competition_forbid_ordinary(p_room_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'fifo',payload);
 if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.phase_v2<>'SERIES_COMPLETE' or exists(select from public.room_series where room_id=r.id and not complete)
 then raise exception 'INVALID_PHASE'; end if;
 select g.id into last_id from public.series_games g join public.room_series s on s.id=g.series_id
 where s.room_id=r.id and g.cancelled_at is null order by s.round_no desc,g.game_no desc limit 1;
 update public.room_queue_entries set status='removed' where room_id=r.id and status in ('waiting','selected')
 and member_id in(select member_id from public.game_players where game_id=last_id);
 insert into public.room_queue_entries(room_id,member_id)
 select r.id,p.member_id from public.game_players p join public.room_members m on m.id=p.member_id
 where p.game_id=last_id and m.room_id=r.id and m.status='active' order by p.slot;
 prep:=public.room_v2_prepare(r.id,false);
 update public.room_game_preparations set rotation='requeue' where id=prep;
 return public.room_v2_finish(r.id,p_command_id,'fifo',payload,jsonb_build_object('preparation_id',prep));
end $$;

-- Accounts must belong to a community shared with the Host. For event Rooms
-- only the event's own community is eligible. Never trust client supplied names.
create function public.add_room_batch_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_people jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb:=jsonb_build_object('version',p_version,'people',p_people);
 result jsonb; item jsonb; n integer:=0; used integer; uid uuid; cid uuid; label text; member uuid;
 ids uuid[]:='{}'; labels text[]:='{}';
begin
 perform public.competition_forbid_ordinary(p_room_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'batch',payload);
 if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.host_user_id is distinct from auth.uid() then raise exception 'Host required' using errcode='42501'; end if;
 if jsonb_typeof(p_people) is distinct from 'array' or jsonb_array_length(p_people) not between 1 and 50
 then raise exception 'Dòng 1: Cần từ 1 đến 50 người.'; end if;
 select count(*) into used from public.room_queue_entries where room_id=r.id and status in ('waiting','selected');
 for item in select value from jsonb_array_elements(p_people) loop
  n:=n+1;
  if used+n>50 then raise exception 'Dòng %: Phòng đã đủ 50 người.',n; end if;
  uid:=null;
  if item ? 'userId' then
   begin
    uid:=(item->>'userId')::uuid;
    cid:=(item->>'communityId')::uuid;
   exception when invalid_text_representation then raise exception 'Dòng %: Mã không hợp lệ.',n; end;
   perform 1 from public.communities c join public.community_members h on h.community_id=c.id
    join public.community_members m on m.community_id=c.id
    where c.id=cid and c.deleted_at is null and h.user_id=auth.uid() and m.user_id=uid
    and (r.community_event_id is null or exists(select from public.community_events e where e.id=r.community_event_id and e.community_id=c.id))
    for share of c,h,m;
   if not found then raise exception 'Dòng %: Không thuộc cộng đồng của phòng.',n; end if;
   if uid=any(ids) or exists(select from public.room_members where room_id=r.id and user_id=uid and status<>'left')
   then raise exception 'Dòng %: Đã có trong phòng hoặc đã bị xóa.',n; end if;
   label:=left(public.community_person(uid)->>'display_name',40);
  elsif jsonb_typeof(item->'name')='string' then label:=btrim(item->>'name');
  else raise exception 'Dòng %: Thiếu tên.',n; end if;
  if coalesce(length(btrim(label)),0) not between 1 and 40 then raise exception 'Dòng %: Tên cần 1–40 ký tự.',n; end if;
  ids:=array_append(ids,uid); labels:=array_append(labels,label);
 end loop;
 for i in 1..n loop
  insert into public.room_members(room_id,user_id,member_kind,display_name)
   values(r.id,ids[i],case when ids[i] is null then 'guest' else 'account' end,labels[i])
   on conflict(room_id,user_id) do update set status='active',left_at=null,display_name=excluded.display_name
   where room_members.status='left' returning id into strict member;
  insert into public.room_queue_entries(room_id,member_id) values(r.id,member);
 end loop;
 return public.room_v2_finish(r.id,p_command_id,'batch',payload);
end $$;
revoke all on function public.rotate_series_fifo_v2(uuid,bigint,uuid),public.add_room_batch_v2(uuid,bigint,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.rotate_series_fifo_v2(uuid,bigint,uuid),public.add_room_batch_v2(uuid,bigint,uuid,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
