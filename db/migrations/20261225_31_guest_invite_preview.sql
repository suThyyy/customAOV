-- HUY-102: let guests (anon and anonymous-auth sessions) read room invite preview by code.
-- Permanent accounts get the identical result as migration 10; guests get the same keys with my_status = null.
-- Applies after 20261224_28_broadcast_v2_feature.sql as postgres. No new tables, no other grants/policies/RLS changed.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.guard_broadcast_v2_feature()') is null
  or to_regprocedure('public.hide_broadcast_v2_when_off()') is null then
  raise exception 'Apply 20261224_28 first';
 end if;
 if (select md5(replace(prosrc,E'\r\n',E'\n')) from pg_proc where oid=to_regprocedure('public.read_room_invite_preview_v2(text)'))
  is distinct from '329ff071745fa8ad47665dc4b8364002' then
  raise exception 'read_room_invite_preview_v2 differs from 20261210_10';
 end if;
end $$;

create or replace function public.read_room_invite_preview_v2(p_invite_code text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare
 r public.rooms;
 v_uid uuid:=case when auth.uid() is not null and coalesce(auth.role(),'')='authenticated'
  and not public.huy9_is_anonymous_session() then auth.uid() end;
begin
 if p_invite_code is null or btrim(p_invite_code)='' then
  raise exception 'Room not found' using errcode='P0002';
 end if;
 select * into r from public.rooms where invite_code=btrim(p_invite_code) and lifecycle_contract_version=2;
 if not found then raise exception 'Room not found' using errcode='P0002'; end if;
 return jsonb_build_object('room_id',r.id,'room_name',r.room_name,'room_mode',r.room_mode,'best_of',r.best_of,
  'play_style',r.play_style,'visibility',r.visibility,'status',r.status,'phase',r.phase_v2,
  'host_name',coalesce((select display_name from public.room_members where room_id=r.id and user_id=r.host_user_id),
   (select display_name from public.profiles where id=r.host_user_id)),
  'active_members',(select count(*) from public.room_members where room_id=r.id and status='active'),
  'my_status',case when v_uid is null then null else (select status from public.room_members where room_id=r.id and user_id=v_uid) end);
end $$;

revoke all on function public.read_room_invite_preview_v2(text) from public,anon,authenticated,service_role;
grant execute on function public.read_room_invite_preview_v2(text) to anon,authenticated;
notify pgrst, 'reload schema';
commit;
