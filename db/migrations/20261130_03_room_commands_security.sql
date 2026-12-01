-- HUY-36: internal transaction/receipt kernel. No public mutation entrypoint yet.
begin;
create function public.room_v2_lock(p_room uuid,p_version bigint) returns public.rooms
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms;
begin
 perform public.require_room_organizer(p_room);
 select * into r from public.rooms where id=p_room for update;
 if not found or r.status<>'open' then raise exception 'Open Room required'; end if;
 if r.lifecycle_contract_version<>2 or not coalesce((select operate_enabled from public.room_modes_release),false)
 then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
 if p_version is distinct from r.version then raise exception 'Room changed; refresh and retry' using errcode='40001'; end if;
 return r;
end $$;
create function public.room_v2_receipt(p_room uuid,p_command uuid,p_operation text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare old public.room_command_receipts;
begin
 perform public.require_room_organizer(p_room);
 perform 1 from public.rooms where id=p_room for update;
 if not found or p_command is null then raise exception 'Room and command required'; end if;
 select * into old from public.room_command_receipts where room_id=p_room and command_id=p_command;
 if not found then return null; end if;
 if old.actor_id<>auth.uid() or old.operation<>p_operation
  or old.payload_hash<>encode(extensions.digest(p_payload::text,'sha256'),'hex') then
  raise exception 'COMMAND_PAYLOAD_MISMATCH';
 end if;
 return old.result_reference || jsonb_build_object('replayed',true);
end $$;
create function public.room_v2_finish(p_room uuid,p_command uuid,p_operation text,p_payload jsonb,p_reference jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare result jsonb; v bigint;
begin
 update public.rooms set version=version+1 where id=p_room returning version into v;
 result:=p_reference || jsonb_build_object('room_id',p_room,'version',v,'command_id',p_command,'replayed',false);
 insert into public.room_command_receipts(room_id,command_id,actor_id,operation,payload_hash,result_reference)
 values(p_room,p_command,auth.uid(),p_operation,encode(extensions.digest(p_payload::text,'sha256'),'hex'),result);
 return result;
end $$;
revoke all on function public.room_v2_lock(uuid,bigint),public.room_v2_receipt(uuid,uuid,text,jsonb),
 public.room_v2_finish(uuid,uuid,text,jsonb,jsonb) from public,anon,authenticated,service_role;
commit;
