-- discover_rooms_v2 also returns what the public Room list shows: Host name, active members, round state and
-- whether the caller is already in the Room. Existing keys, signature, owner and ACL are unchanged. Run as postgres.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regclass('public.community_events') is null then raise exception 'Apply 20261210_12 first'; end if;
 if (select md5(replace(prosrc,E'\r\n',E'\n')) from pg_proc where oid=to_regprocedure('public.discover_rooms_v2()')) is distinct from 'c75ffc4d94601a3a69108aba3b0fb982' then
  raise exception 'discover_rooms_v2 differs from 20261130_07'; end if;
end $$;
create or replace function public.discover_rooms_v2() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then raise exception 'Permanent account required' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',r.id,'room_name',r.room_name,'room_mode',r.room_mode,
  'best_of',r.best_of,'play_style',r.play_style,'allocation_mode',r.allocation_mode,'invite_code',r.invite_code,'lifecycle_contract_version',r.lifecycle_contract_version,
  'host_name',(select nullif(btrim(p.display_name),'') from public.profiles p where p.id=r.host_user_id),
  'member_count',(select count(*) from public.room_members m where m.room_id=r.id and m.status='active'),
  'round_state',r.current_round_state,
  'is_member',r.host_user_id=auth.uid() or exists(select from public.room_members m where m.room_id=r.id and m.user_id=auth.uid() and m.status='active'))
  order by r.created_at desc) from public.rooms r where r.visibility='public' and r.status='open'),'[]');
end $$;
notify pgrst, 'reload schema';
commit;
