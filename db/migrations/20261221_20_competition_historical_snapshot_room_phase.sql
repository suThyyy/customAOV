-- HUY-62. Migration 19 baseline. No backfill. See TEAM_TOURNAMENT_MIGRATION_REVIEW.
begin;
do $audit$
declare item record; fn pg_proc; sig text;
begin
 for item in select * from (values
  ('public.competition_progress(uuid)','636ba9c374466d18b4d9ae2f24f74054','p_id',false,false,'void'),
  ('public.command_competition_room(uuid,bigint,uuid,jsonb)','46cf4a71b4b73287a8869c50316d3a4d','p_room_id,p_version,p_command_id,p_action',true,false,'jsonb'),
  ('public.read_competition(uuid,uuid)','84c1ee28750b9c70df87181589b61841','p_tournament_id,p_community_id',true,true,'jsonb'),
  ('public.read_game_detail_v2(uuid)','848ce990076a37351db1190032b553f1','p_game_id',true,false,'jsonb')
 ) x(signature,digest,args,auth_allowed,anon_allowed,ret) loop
  select * into strict fn from pg_proc where oid=to_regprocedure(item.signature);
  if md5(btrim(replace(fn.prosrc,E'\r\n',E'\n'),E' \t\r\n'))<>item.digest
   or array_to_string(fn.proargnames,',') is distinct from item.args
   or fn.prorettype<>item.ret::regtype or not fn.prosecdef or fn.proowner<>'postgres'::regrole
   or fn.proconfig is distinct from array['search_path=pg_catalog, public']
   or has_function_privilege('anon',fn.oid,'execute')<>item.anon_allowed
   or has_function_privilege('authenticated',fn.oid,'execute')<>item.auth_allowed
   or exists(select from aclexplode(coalesce(fn.proacl,acldefault('f',fn.proowner))) a
     where a.grantee not in (fn.proowner,'anon'::regrole,'authenticated'::regrole))
  then raise exception 'Contract drift: %',item.signature;end if;
 end loop;
 foreach sig in array array['community_person(uuid)','read_game_roster(uuid)','can_read_game_roster(uuid)',
  'huy9_can_access_room(uuid)','read_competition_room(uuid)','read_competition_achievements(uuid)',
  'community_uid()','community_role(uuid,uuid)','competition_core_start(uuid,bigint,uuid,uuid)',
  'competition_core_confirm(uuid,bigint,uuid,uuid,text,text,boolean)','command_competition(uuid,jsonb)','assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)'] loop
  if to_regprocedure('public.'||sig) is null then raise exception 'Missing dependency %',sig;end if;
 end loop;
 perform p.display_name,p.avatar_url,g.current_rank,g.main_roles[1],h.captured_at,h.sealed,gp.member_id,
  r.phase_v2,r.competition_team_a_id,r.competition_team_b_id,reg.historical_roster
 from public.profiles p,public.game_profiles g,public.game_roster_snapshots h,public.game_players gp,
  public.rooms r,public.competition_registrations reg where false;
 if exists(select from public.competition_registrations where jsonb_typeof(historical_roster)<>'array')
 or exists(select from pg_class where oid in ('public.game_players'::regclass,'public.game_roster_snapshots'::regclass,
  'public.competition_registrations'::regclass,'public.competition_matches'::regclass) and not relrowsecurity)
 or not exists(select from pg_constraint where conrelid='public.rooms'::regclass and contype='c'
  and pg_get_constraintdef(oid) like '%phase_v2%OPEN%PREPARING%IN_GAME%BETWEEN_GAMES%MATCH_COMPLETE%SERIES_COMPLETE%CLOSED%')
 or not exists(select from pg_trigger where tgrelid='public.game_players'::regclass and tgname='immutable_game_players' and tgenabled='O')
 then raise exception 'Baseline RLS, roster or phase constraint mismatch';end if;
 if to_regclass('public.competition_game_snapshots') is not null or current_user<>'postgres'
 then raise exception 'Expected postgres on migration 19 baseline';end if;
end $audit$;

-- Core exposes game_players directly. Keep the tournament-only projection private.
create table public.competition_game_snapshots(
 game_id uuid primary key references public.game_roster_snapshots(game_id),
 players jsonb not null check(jsonb_typeof(players)='object'
   and jsonb_array_length(jsonb_path_query_array(players,'$.*'))=10)
);
alter table public.competition_game_snapshots enable row level security;
revoke all on public.competition_game_snapshots from public,anon,authenticated,service_role;

create function public.competition_snapshot_immutable() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 raise exception 'TOURNAMENT_GAME_SNAPSHOT_IMMUTABLE';
end $$;
revoke all on function public.competition_snapshot_immutable() from public,anon,authenticated,service_role;
create trigger competition_snapshot_immutable before update or delete or truncate
 on public.competition_game_snapshots for each statement execute function public.competition_snapshot_immutable();

create function public.competition_snapshot_member(p_account uuid,p_captain boolean,p_at timestamptz)
returns jsonb language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_build_object('account_id',p_account,'captain',p_captain,'snapshot_at',p_at,
  'display_name',person->'display_name','rank',person->'rank','lane',person->'lane',
  -- No arbitrary external links, signed endpoints, credentials, fragments or query strings.
  'avatar_url',case when p.avatar_url ~ '^https://[a-z0-9]+[.]supabase[.]co/storage/v1/object/public/[A-Za-z0-9_./-]+$'
    and strpos(p.avatar_url,'..')=0 then p.avatar_url end)
 from (select public.community_person(p_account) person) src left join public.profiles p on p.id=p_account
$$;

create function public.competition_detail_roster(p_game_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare base jsonb:=public.read_game_roster(p_game_id); extras jsonb;
begin
 select s.players into extras from public.competition_game_snapshots s where s.game_id=p_game_id;
 if not found then return base;end if;
 -- Core still owns slot, team and identity. Actual lane/hero stay in game.assignments.
 return jsonb_set(base,'{players}',(
  select jsonb_agg(p.value||(x.profile-'lane')||jsonb_build_object('preferred_lane',x.profile->'lane') order by p.ord)
  from jsonb_array_elements(base->'players') with ordinality p(value,ord)
  cross join lateral (select extras->(p.value->>'member_id') profile) x));
end $$;
revoke all on function public.competition_snapshot_member(uuid,boolean,timestamptz),
 public.competition_detail_roster(uuid) from public,anon,authenticated,service_role;

-- Replace just the audited anchors. Check full bodies before/after and retain catalog metadata.
do $patch$
declare item record; fn oid; ddl text; original jsonb;
begin
 for item in select * from (values
  ('public.competition_progress(uuid)',$anchor$jsonb_agg(jsonb_build_object(
    'account_id',tm.account_id,'captain',tm.account_id=ct.captain_id))$anchor$,
   $anchor$jsonb_agg(public.competition_snapshot_member(
    tm.account_id,tm.account_id=ct.captain_id,statement_timestamp()) order by tm.account_id)$anchor$),
  ('public.command_competition_room(uuid,bigint,uuid,jsonb)',$anchor$update public.competition_matches set series_id=(result->>'series_id')::uuid$anchor$,
   $anchor$-- Only a successful tournament START has a sealed ten-player Core roster.
  insert into public.competition_game_snapshots(game_id,players)
   select (result->>'game_id')::uuid,jsonb_object_agg(gp.member_id,
    public.competition_snapshot_member(rm.user_id,rm.user_id=ct.captain_id,h.captured_at))
   from public.game_roster_snapshots h
   join public.game_players gp on gp.game_id=h.game_id
   join public.room_members rm on rm.id=gp.member_id and rm.room_id=r.id and rm.user_id is not null
   join public.competition_teams ct on ct.id=case gp.team when 'a' then m.team_a else m.team_b end
   where h.game_id=(result->>'game_id')::uuid and h.sealed and h.room_id=r.id;
  update public.competition_matches set series_id=(result->>'series_id')::uuid$anchor$),
  ('public.read_competition(uuid,uuid)',$anchor$jsonb_agg(to_jsonb(m) order by m.node_id)
    from public.competition_matches m where$anchor$,
   $anchor$jsonb_agg(to_jsonb(m)||jsonb_build_object('room_phase',
     case when rr.id is not null and me is not null and
       (t.btc_id=me or exists(select from public.competition_team_members tm
         where tm.account_id=me and tm.team_id in (m.team_a,m.team_b))
        or public.huy9_can_access_room(rr.id))
      then case when rr.status='closed' then 'CLOSED' else rr.phase_v2 end end) order by m.node_id)
    from public.competition_matches m left join public.rooms rr on rr.id=m.room_id
     and rr.competition_tournament_id=t.id and rr.competition_node_id=m.node_id
     and rr.competition_team_a_id=m.team_a and rr.competition_team_b_id=m.team_b
    where$anchor$),
  ('public.read_game_detail_v2(uuid)',$anchor$public.read_game_roster(g.id)$anchor$,
   $anchor$public.competition_detail_roster(g.id)$anchor$)
 ) v(signature,needle,replacement) loop
  fn:=item.signature::regprocedure;
  select pg_get_functiondef(fn),to_jsonb(p)-'prosrc' into strict ddl,original from pg_proc p where oid=fn;
  if cardinality(string_to_array(ddl,item.needle))<>2 then raise exception 'Anchor mismatch %',item.signature;end if;
  execute replace(ddl,item.needle,item.replacement);
  if original is distinct from (select to_jsonb(p)-'prosrc' from pg_proc p where oid=fn)
  then raise exception 'Unexpected metadata change %',item.signature;end if;
 end loop;
end $patch$;

do $audit$
declare item record; fn pg_proc; sig text;
begin
 for item in select * from (values
  ('public.competition_progress(uuid)','121c2688086f0054b3f6b58a6b2a10ed','p_id',false,false,'void'),
  ('public.command_competition_room(uuid,bigint,uuid,jsonb)','e128a19fe78f9dfc133b8b07d8367a6c','p_room_id,p_version,p_command_id,p_action',true,false,'jsonb'),
  ('public.read_competition(uuid,uuid)','addadae5cff2bb8ae08c50760646dd5d','p_tournament_id,p_community_id',true,true,'jsonb'),
  ('public.read_game_detail_v2(uuid)','cd7aac2fb56366071ef9627030d0de1b','p_game_id',true,false,'jsonb')
 ) x(signature,digest,args,auth_allowed,anon_allowed,ret) loop
  select * into strict fn from pg_proc where oid=to_regprocedure(item.signature);
  if md5(btrim(replace(fn.prosrc,E'\r\n',E'\n'),E' \t\r\n'))<>item.digest
   or array_to_string(fn.proargnames,',') is distinct from item.args
   or fn.prorettype<>item.ret::regtype or not fn.prosecdef or fn.proowner<>'postgres'::regrole
   or fn.proconfig is distinct from array['search_path=pg_catalog, public']
   or has_function_privilege('anon',fn.oid,'execute')<>item.anon_allowed
   or has_function_privilege('authenticated',fn.oid,'execute')<>item.auth_allowed
   or exists(select from aclexplode(coalesce(fn.proacl,acldefault('f',fn.proowner))) a
     where a.grantee not in (fn.proowner,'anon'::regrole,'authenticated'::regrole))
  then raise exception 'Contract drift: %',item.signature;end if;
 end loop;
 foreach sig in array array['community_person(uuid)','read_game_roster(uuid)','can_read_game_roster(uuid)',
  'huy9_can_access_room(uuid)','read_competition_room(uuid)','read_competition_achievements(uuid)',
  'community_uid()','community_role(uuid,uuid)','competition_core_start(uuid,bigint,uuid,uuid)',
  'competition_core_confirm(uuid,bigint,uuid,uuid,text,text,boolean)','command_competition(uuid,jsonb)','assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)'] loop
  if to_regprocedure('public.'||sig) is null then raise exception 'Missing dependency %',sig;end if;
 end loop;
 perform p.display_name,p.avatar_url,g.current_rank,g.main_roles[1],h.captured_at,h.sealed,gp.member_id,
  r.phase_v2,r.competition_team_a_id,r.competition_team_b_id,reg.historical_roster
 from public.profiles p,public.game_profiles g,public.game_roster_snapshots h,public.game_players gp,
  public.rooms r,public.competition_registrations reg where false;
 if exists(select from public.competition_registrations where jsonb_typeof(historical_roster)<>'array')
 or exists(select from pg_class where oid in ('public.game_players'::regclass,'public.game_roster_snapshots'::regclass,
  'public.competition_registrations'::regclass,'public.competition_matches'::regclass) and not relrowsecurity)
 or not exists(select from pg_constraint where conrelid='public.rooms'::regclass and contype='c'
  and pg_get_constraintdef(oid) like '%phase_v2%OPEN%PREPARING%IN_GAME%BETWEEN_GAMES%MATCH_COMPLETE%SERIES_COMPLETE%CLOSED%')
 or not exists(select from pg_trigger where tgrelid='public.game_players'::regclass and tgname='immutable_game_players' and tgenabled='O')
 then raise exception 'Baseline RLS, roster or phase constraint mismatch';end if;
 if not exists(select from pg_class where oid='public.competition_game_snapshots'::regclass and relrowsecurity
   and relowner='postgres'::regrole)
 or not exists(select from pg_trigger where tgrelid='public.competition_game_snapshots'::regclass
   and tgname='competition_snapshot_immutable' and tgenabled='O')
 or not exists(select from pg_constraint where conrelid='public.competition_game_snapshots'::regclass
   and contype='f' and confrelid='public.game_roster_snapshots'::regclass)
 or exists(select from pg_roles where rolname in ('anon','authenticated','service_role')
   and has_table_privilege(oid,'public.competition_game_snapshots','select,insert,update,delete,truncate'))
 then raise exception 'Unsafe game metadata access';end if;
 foreach sig in array array['competition_snapshot_member(uuid,boolean,timestamptz)','competition_detail_roster(uuid)'] loop
  select * into strict fn from pg_proc where oid=to_regprocedure('public.'||sig);
  if fn.proowner<>'postgres'::regrole or not fn.prosecdef or fn.proconfig is distinct from array['search_path=pg_catalog, public']
   or exists(select from aclexplode(coalesce(fn.proacl,acldefault('f',fn.proowner))) a where a.grantee<>fn.proowner)
  then raise exception 'Helper security drift %',sig;end if;
 end loop;
end $audit$;
commit;
