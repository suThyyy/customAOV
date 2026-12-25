-- Public Room list, one page at a time. discover_rooms_v2 is unchanged: joining from the list and clients
-- released before this migration still call it. Run as postgres.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.discover_rooms_v2()') is null then raise exception 'Apply 20261211_13 first'; end if;
end $$;
create function public.discover_rooms_page_v2(p_query text default null,p_style text default null,p_limit integer default 20,p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare q text:=nullif(lower(btrim(p_query)),''); total bigint; items jsonb;
 size integer:=greatest(1,least(coalesce(p_limit,20),50)); skip integer:=greatest(0,coalesce(p_offset,0));
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then raise exception 'Permanent account required' using errcode='42501'; end if;
 if p_style is not null and p_style not in ('fun','tryhard') then raise exception 'Invalid play style' using errcode='22023'; end if;
 with matched as materialized (
  select r.id,r.created_at,nullif(btrim(p.display_name),'') host_name
  from public.rooms r left join public.profiles p on p.id=r.host_user_id
  where r.visibility='public' and r.status='open'
   and (p_style is null or (r.play_style='fun')=(p_style='fun'))
   and (q is null or strpos(lower(concat_ws(' ',r.room_name,nullif(btrim(p.display_name),''))),q)>0)
 ), picked as (
  select * from matched order by created_at desc,id limit size offset skip
 )
 select (select count(*) from matched),coalesce((select jsonb_agg(jsonb_build_object('room_id',r.id,'room_name',r.room_name,'room_mode',r.room_mode,
  'best_of',r.best_of,'play_style',r.play_style,'allocation_mode',r.allocation_mode,'invite_code',r.invite_code,'lifecycle_contract_version',r.lifecycle_contract_version,
  'host_name',x.host_name,
  'member_count',(select count(*) from public.room_members m where m.room_id=r.id and m.status='active'),
  'round_state',r.current_round_state,
  'is_member',r.host_user_id=auth.uid() or exists(select from public.room_members m where m.room_id=r.id and m.user_id=auth.uid() and m.status='active'))
  order by x.created_at desc,x.id) from picked x join public.rooms r on r.id=x.id),'[]') into total,items;
 return jsonb_build_object('items',items,'total',total);
end $$;
revoke all on function public.discover_rooms_page_v2(text,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.discover_rooms_page_v2(text,text,integer,integer) to authenticated;
notify pgrst, 'reload schema';
commit;
