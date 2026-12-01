begin;
create function public.rotate_normal_match_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_completed_game_id uuid,p_action text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; latest uuid; prep uuid;
begin
 payload:=jsonb_build_object('version',p_version,'completed_game_id',p_completed_game_id,'action',p_action);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'rotate',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.room_mode<>'NORMAL' or r.phase_v2<>'MATCH_COMPLETE' or p_action is null or p_action not in ('keep','refresh') then raise exception 'INVALID_PHASE_OR_ROTATION'; end if;
 select g.id into latest from public.series_games g join public.room_series s on s.id=g.series_id
  where s.room_id=r.id order by s.round_no desc,g.game_no desc limit 1;
 if latest is distinct from p_completed_game_id then raise exception 'Completed Game changed'; end if;
 if p_action='refresh' then
  -- Playing membership includes the Host if they played. Ownership/roles are separate.
  update public.room_members set status='left',left_at=statement_timestamp()
   where room_id=r.id and status='active' and id in(select member_id from public.game_players where game_id=latest);
  update public.room_queue_entries set status='removed' where room_id=r.id and status in ('waiting','selected')
   and member_id in(select member_id from public.game_players where game_id=latest);
 end if;
 prep:=public.room_v2_prepare(r.id,p_action='keep');
 update public.room_game_preparations set rotation=p_action where id=prep;
 return public.room_v2_finish(r.id,p_command_id,'rotate',payload,jsonb_build_object('preparation_id',prep));
end $$;
revoke all on function public.rotate_normal_match_v2(uuid,bigint,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.rotate_normal_match_v2(uuid,bigint,uuid,uuid,text) to authenticated;
commit;
