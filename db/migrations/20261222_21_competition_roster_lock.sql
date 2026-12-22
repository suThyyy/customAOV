-- After migration 20. Run as postgres, with tournament writes paused during deployment.
-- No backfill: an already opened generation cannot reconstruct its opening roster.
-- It retains v20 semantics until completion or regeneration. New generations lock on OPEN.
begin;
do $$
begin
 if current_user <> 'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 perform public.competition_lock();
 perform 'public.competition_snapshot_member(uuid,boolean,timestamptz)'::regprocedure;
 perform 'public.competition_game_snapshots'::regclass;
end $$;

-- Distinguish first-open snapshots from the historical completion snapshots of v20.
alter table public.competition_registrations
 add column roster_locked_at timestamptz,
 add constraint competition_locked_roster_valid check (
  roster_locked_at is null or (status='approved' and historical_roster is not null
   and jsonb_typeof(historical_roster)='array' and jsonb_array_length(historical_roster) between 5 and 10)
 );

create function public.competition_guard_locked_registration() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if old.roster_locked_at is not null then raise exception 'TOURNAMENT_ROSTER_LOCKED'; end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
revoke all on function public.competition_guard_locked_registration() from public,anon,authenticated,service_role;
create trigger competition_locked_registration before update or delete on public.competition_registrations
 for each row execute function public.competition_guard_locked_registration();

-- Caller has acquired competition_lock, the tournament row and a ready match.
-- Capture every approved team in the same transaction as first Room creation.
create function public.competition_freeze_rosters(p_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare
 t public.competition_tournaments;
 frozen_at timestamptz:=clock_timestamp();
 n integer;
begin
 select * into strict t from public.competition_tournaments where id=p_id for update;
 if t.locked_at is not null then return; end if;
 if exists(select from public.competition_matches cm where cm.tournament_id=t.id
           and cm.graph_version=t.graph_version and cm.room_id is not null) then
  -- Generation already opened before this migration. Never synthesize a past snapshot.
  return;
 end if;
 if t.state<>'READY' or t.graph is null then raise exception 'INVALID_STATE'; end if;
 n:=(t.graph->>'count')::integer;
 if n is null or n<2 or (select count(*) from jsonb_each(t.placements))<>n
  or (select count(*) from public.competition_registrations reg where reg.tournament_id=t.id and reg.status='approved')<>n
  or (select count(distinct reg.team_id) from jsonb_array_elements(t.graph->'initial') s
      join public.competition_registrations reg on reg.tournament_id=t.id and reg.status='approved'
       and reg.team_id::text=t.placements->>(s->>'slot'))<>n
 then raise exception 'PLACEMENTS_INCOMPLETE'; end if;

 if exists(select from public.competition_registrations reg
  join public.competition_teams ct on ct.id=reg.team_id
  left join public.competition_team_members tm on tm.team_id=ct.id
  where reg.tournament_id=t.id and reg.status='approved'
  group by ct.id,ct.captain_id,ct.deleted_at
  having ct.deleted_at is not null or count(tm.account_id) not between 5 and 10
   or count(*) filter(where tm.account_id=ct.captain_id)<>1)
 then raise exception 'INVALID_TOURNAMENT_ROSTER'; end if;
 if exists(select tm.account_id from public.competition_registrations reg
  join public.competition_team_members tm on tm.team_id=reg.team_id
  where reg.tournament_id=t.id and reg.status='approved' group by tm.account_id having count(*)>1)
 then raise exception 'TOURNAMENT_ACCOUNT_DUPLICATE'; end if;

 update public.competition_registrations reg
 set team_name=ct.name,team_logo=ct.logo,roster_locked_at=frozen_at,
  historical_roster=(select jsonb_agg(public.competition_snapshot_member(
    tm.account_id,tm.account_id=ct.captain_id,frozen_at) ||
    jsonb_build_object('handle',public.community_person(tm.account_id)->'handle') order by tm.account_id)
    from public.competition_team_members tm where tm.team_id=reg.team_id)
 from public.competition_teams ct
 where reg.tournament_id=t.id and reg.status='approved' and ct.id=reg.team_id;
 update public.competition_tournaments set locked_at=frozen_at,state='IN_PROGRESS',version=version+1 where id=t.id;
end $$;

-- Private, scoped to the two participants (or just the winner). Only legacy Rooms
-- consult Community membership. No FK from a frozen player to a mutable Team slot.
create function public.competition_eligible(p_id uuid,p_a uuid,p_b uuid default null)
returns table(team_id uuid,account_id uuid,captain boolean,person jsonb)
language sql stable security definer set search_path=pg_catalog,public as $$
 select reg.team_id,(h.value->>'account_id')::uuid,(h.value->>'captain')::boolean,
  jsonb_build_object('user_id',h.value->'account_id','display_name',h.value->'display_name',
   'handle',h.value->'handle','rank',h.value->'rank','lane',h.value->'lane')
 from public.competition_registrations reg cross join lateral jsonb_array_elements(reg.historical_roster) h
 where reg.tournament_id=p_id and reg.team_id in (p_a,p_b) and reg.status='approved' and reg.roster_locked_at is not null
 union all
 select tm.team_id,tm.account_id,tm.account_id=ct.captain_id,public.community_person(tm.account_id)
 from public.competition_registrations reg
 join public.competition_team_members tm on tm.team_id=reg.team_id
 join public.competition_teams ct on ct.id=tm.team_id
 where reg.tournament_id=p_id and reg.team_id in (p_a,p_b) and reg.status='approved' and reg.roster_locked_at is null
$$;
revoke all on function public.competition_freeze_rosters(uuid),public.competition_eligible(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Apply the reviewed changes only to the exact v20 bodies. Check the complete
-- result and retain signatures, grants, owner and function settings.
do $patch$
declare item record; fn pg_proc; ddl text; meta jsonb; pair text[];
begin
 for item in select * from (values
  ('public.competition_integrity()','87c51dee3ea78406b6edb4f7ba1d505e','3e8e9faab147a8b61e15d625e3aed31a',false,false,false,
   array[[$src$where r.status='approved' and t.state<>'COMPLETED'$src$,$src$where r.status='approved' and r.roster_locked_at is null and t.state<>'COMPLETED'$src$]]),
  ('public.command_competition(uuid,jsonb)','2d13b87781ef302cdc6f7bd2e7bce234','94081dcacf7f8d13702a914224f7f5f4',true,false,true,
   array[[$src$where r.status='approved' and t.state<>'COMPLETED'$src$,$src$where r.status='approved' and r.roster_locked_at is null and t.state<>'COMPLETED'$src$]]),
  ('public.open_competition_room(uuid,text)','7781dc3576e6382e975d96dd8e8e3eca','99a38bb7a7cd57d00a7de951812b9f67',true,false,true,
   array[[$src$ r:=gen_random_uuid();$src$,$src$ perform public.competition_freeze_rosters(t.id);
 r:=gen_random_uuid();$src$]]),
  ('public.command_competition_room(uuid,bigint,uuid,jsonb)','e128a19fe78f9dfc133b8b07d8367a6c','5498cf75a97f6c597aaa73e4c16853ec',true,false,false,
   array[[$src$public.competition_team_members$src$,$src$public.competition_eligible(t.id,m.team_a,m.team_b)$src$],
          [$src$rm.user_id=ct.captain_id,h.captured_at$src$,$src$ct.captain,h.captured_at$src$],
          [$src$join public.competition_teams ct on ct.id=case gp.team$src$,$src$join public.competition_eligible(t.id,m.team_a,m.team_b) ct on ct.account_id=rm.user_id and ct.team_id=case gp.team$src$],
          [$src$-- Stale starters are removed for the next preparation, never from Game snapshots.$src$,$src$-- Reconcile eligibility against the frozen list (live for legacy Rooms only).$src$]]),
  ('public.competition_progress(uuid)','121c2688086f0054b3f6b58a6b2a10ed','091fc2c2830f4e9a1d09c87bb0ff291c',false,false,false,
   array[[$src$select name into team_name from public.competition_teams where id=winner;$src$,$src$select case when reg.roster_locked_at is null then ct.name else reg.team_name end
   into strict team_name from public.competition_registrations reg
   join public.competition_teams ct on ct.id=reg.team_id
   where reg.tournament_id=t.id and reg.team_id=winner;$src$],
          [$src$from public.competition_team_members where team_id=winner$src$,$src$from public.competition_eligible(t.id,winner)$src$],
          [$src$where tm.team_id=r.team_id),'[]') where tournament_id=t.id;$src$,$src$where tm.team_id=r.team_id),'[]') where tournament_id=t.id and r.roster_locked_at is null;$src$]]),
  ('public.read_competition(uuid,uuid)','addadae5cff2bb8ae08c50760646dd5d','ead248f60ea8e653cddbdbbfe2936161',true,true,false,
   array[[$src$case when t.state='COMPLETED' then$src$,$src$case when r.roster_locked_at is not null or t.state='COMPLETED' then$src$],
          [$src$exists(select from public.competition_team_members tm$src$,$src$exists(select from public.competition_eligible(t.id,m.team_a,m.team_b) tm$src$]]),
  ('public.read_competition_room(uuid)','16192a707676c591ea8a51ae9c2e3a03','da700534e0647f16548d6bbd5d1ce5cd',true,false,false,
   array[[$src$public.competition_team_members$src$,$src$public.competition_eligible(t.id,m.team_a,m.team_b)$src$],
          [$src$public.community_person(tm.account_id)||jsonb_build_object($src$,$src$tm.person||jsonb_build_object($src$]])
 ) changes(signature,baseline,expected,authenticated_ok,anon_ok,extensions_path,edits) loop
  select * into strict fn from pg_proc where oid=to_regprocedure(item.signature);
  if not fn.prosecdef or fn.proowner<>'postgres'::regrole
   or fn.proconfig is distinct from array[case when item.extensions_path
    then 'search_path=pg_catalog, public, extensions' else 'search_path=pg_catalog, public' end]
   or has_function_privilege('authenticated',fn.oid,'execute')<>item.authenticated_ok
   or has_function_privilege('anon',fn.oid,'execute')<>item.anon_ok
   or has_function_privilege('service_role',fn.oid,'execute')
   or md5(btrim(replace(fn.prosrc,E'\r\n',E'\n'),E' \t\r\n'))<>item.baseline
  then raise exception 'Migration 21 contract drift: %',item.signature; end if;
  meta:=to_jsonb(fn)-'prosrc';
  ddl:=replace(pg_get_functiondef(fn.oid),E'\r\n',E'\n');
  foreach pair slice 1 in array item.edits loop
   if strpos(ddl,pair[1])=0 then raise exception 'Missing anchor: %',item.signature; end if;
   ddl:=replace(ddl,pair[1],pair[2]);
  end loop;
  execute ddl;
  if not exists(select from pg_proc p where p.oid=fn.oid and to_jsonb(p)-'prosrc'=meta
    and md5(btrim(replace(p.prosrc,E'\r\n',E'\n'),E' \t\r\n'))=item.expected)
  then raise exception 'Migration 21 postcondition failed: %',item.signature; end if;
 end loop;
end $patch$;
notify pgrst,'reload schema';
commit;
