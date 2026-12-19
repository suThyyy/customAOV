begin;
do $$ begin if current_user<>'postgres' then raise exception 'Reviewed postgres operator required';end if;end $$;
create function public.competition_standings(p_id uuid,p_group integer) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 with t as (select * from public.competition_tournaments where id=p_id),
 slots as (select (s->>'slot')::text slot from t,jsonb_array_elements(t.graph->'initial') s where (s->>'group')::integer=p_group),
 participants as (select (t.placements->>s.slot)::uuid team_id from t,slots s),
 fixtures as (select m.* from public.competition_matches m,t,jsonb_array_elements(t.graph->'nodes') n
  where m.tournament_id=t.id and m.node_id=n->>'id' and (n->>'group')::integer=p_group),
 scores as (select p.team_id,
  coalesce(sum(case when m.winner_id=p.team_id then t.points_per_win else 0 end),0)::integer points,
  coalesce(sum(case when m.team_a=p.team_id then m.score_a-m.score_b else m.score_b-m.score_a end),0)::integer difference,
  count(m.node_id)::integer played
  from participants p cross join t left join fixtures m on m.finalized_at is not null and p.team_id in (m.team_a,m.team_b)
  group by p.team_id),
 ranked as (select s.*,(select count(*) from fixtures f join scores o
   on o.team_id=case when f.team_a=s.team_id then f.team_b else f.team_a end
   where f.winner_id=s.team_id and o.points=s.points and o.difference=s.difference)::integer h2h from scores s),
 marked as (select r.*,count(*) over(partition by points,difference,h2h) tied,
  array_position(o.team_order,r.team_id) fallback
  from ranked r left join public.competition_tie_orders o on o.tournament_id=p_id and o.group_no=p_group)
 select jsonb_build_object('complete',not exists(select from fixtures where finalized_at is null)
   and not exists(select from participants where team_id is null),
  'unresolved',exists(select from marked where tied>1 and fallback is null),
  'rows',coalesce((select jsonb_agg(to_jsonb(x) order by points desc,difference desc,h2h desc,fallback nulls last)
   from marked x),'[]'::jsonb))
$$;

create function public.competition_source(p_id uuid,p_source jsonb) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare kind text:=p_source->>'kind'; team uuid; m public.competition_matches; standing jsonb;
begin
 if kind='BYE' then return jsonb_build_object('ready',true,'team',null);end if;
 if kind='INITIAL' then
  select (placements->>(p_source->>'slot'))::uuid into team from public.competition_tournaments where id=p_id;
  return jsonb_build_object('ready',team is not null,'team',team);
 elsif kind in ('WINNER','LOSER') then
  select * into m from public.competition_matches where tournament_id=p_id and node_id=p_source->>'match';
  if not found or m.finalized_at is null then return jsonb_build_object('ready',false,'team',null);end if;
  return jsonb_build_object('ready',true,'team',case when kind='WINNER' then m.winner_id else m.loser_id end);
 elsif kind='GROUP_RANK' then
  standing:=public.competition_standings(p_id,(p_source->>'group')::integer);
  if (standing->>'complete')::boolean and not (standing->>'unresolved')::boolean then
   team:=(standing->'rows'->((p_source->>'rank')::integer-1)->>'team_id')::uuid;
   return jsonb_build_object('ready',true,'team',team);
  end if;
 end if;
 return jsonb_build_object('ready',false,'team',null);
end $$;

create function public.competition_progress(p_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments; node jsonb; a jsonb;b jsonb; m public.competition_matches;
 changed boolean; winner uuid;team_name text;
begin
 perform public.competition_lock();
 select * into strict t from public.competition_tournaments where id=p_id for update;
 if t.graph is null or t.state='COMPLETED' then return;end if;
 -- Repeated passes handle WB/LB/group sources independently of display order.
 loop
  changed:=false;
  for node in select * from jsonb_array_elements(t.graph->'nodes') loop
   select cm.* into strict m from public.competition_matches cm where cm.tournament_id=t.id and cm.node_id=node->>'id' for update;
   if m.finalized_at is not null then continue;end if;
   a:=public.competition_source(t.id,node->'sources'->0);b:=public.competition_source(t.id,node->'sources'->1);
   -- A known side remains visible even while its opponent is TBD.
   if m.team_a is distinct from (a->>'team')::uuid or m.team_b is distinct from (b->>'team')::uuid then
     update public.competition_matches set team_a=(a->>'team')::uuid,team_b=(b->>'team')::uuid
      where tournament_id=t.id and node_id=m.node_id;
   end if;
   if (a->>'ready')::boolean and (b->>'ready')::boolean then
    if a->>'team' is null or b->>'team' is null then
     update public.competition_matches set result_type='BYE',winner_id=coalesce((a->>'team')::uuid,(b->>'team')::uuid),
      loser_id=null,finalized_at=statement_timestamp() where tournament_id=t.id and node_id=m.node_id;
     changed:=true;
    end if;
   end if;
  end loop;
  exit when not changed;
 end loop;
 select winner_id into winner from public.competition_matches where tournament_id=t.id and node_id=t.graph->>'final' and finalized_at is not null;
 if winner is not null and t.locked_at is not null then
  select name into team_name from public.competition_teams where id=winner;
  insert into public.competition_achievements(tournament_id,account_id,team_id,tournament_name,team_name)
   select t.id,account_id,winner,t.name,team_name from public.competition_team_members where team_id=winner
   on conflict(tournament_id,account_id,kind) do nothing;
  update public.competition_registrations r set team_name=(select name from public.competition_teams where id=r.team_id),
   team_logo=(select logo from public.competition_teams where id=r.team_id),historical_roster=coalesce((select jsonb_agg(jsonb_build_object(
    'account_id',tm.account_id,'captain',tm.account_id=ct.captain_id)) from public.competition_team_members tm
    join public.competition_teams ct on ct.id=tm.team_id where tm.team_id=r.team_id),'[]') where tournament_id=t.id;
  update public.competition_tournaments set state='COMPLETED',champion_team_id=winner,completed_at=statement_timestamp(),version=version+1 where id=t.id;
 end if;
end $$;

-- Called by placement/regeneration before the command returns. Existing logical
-- Rooms survive placement changes; their unstarted preparation is invalidated.
create function public.competition_rebuild_resolution(p_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments; rr public.rooms;
begin
 perform public.competition_lock();
 select * into strict t from public.competition_tournaments where id=p_id for update;
 if t.locked_at is not null or exists(select from public.competition_matches cm
  where cm.tournament_id=p_id and cm.result_type in ('PLAYED','FORFEIT'))
 then raise exception 'GRAPH_LOCKED';end if;
 perform 1 from public.competition_matches cm where cm.tournament_id=p_id order by cm.node_id for update;
 for rr in select r.* from public.rooms r where r.competition_tournament_id=p_id order by r.id for update loop
  if exists(select from public.series_games g join public.room_series s on s.id=g.series_id where s.room_id=rr.id)
  then raise exception 'STARTED_ROOM_CANNOT_REBIND';end if;
  delete from public.competition_lineups l where l.room_id=rr.id;
  delete from public.room_current_players cp where cp.room_id=rr.id;
  update public.room_queue_entries set status='removed' where room_id=rr.id and status in ('selected','waiting');
  update public.room_game_preparations set state='discarded' where room_id=rr.id and state='draft';
  update public.rooms set competition_team_a_id=null,competition_team_b_id=null,
   phase_v2=case when status='closed' then 'CLOSED' else 'OPEN' end,
   current_round_state='idle',version=version+1 where id=rr.id;
 end loop;
 update public.competition_matches set team_a=null,team_b=null,result_type=null,winner_id=null,loser_id=null,
  finalized_at=null,score_a=0,score_b=0 where tournament_id=p_id and graph_version=t.graph_version;
 perform public.competition_progress(p_id);
 -- Bind only fully resolved real matchups; a BYE/TBD Room remains invalid.
 update public.rooms r set competition_team_a_id=cm.team_a,competition_team_b_id=cm.team_b,best_of=cm.best_of
 from public.competition_matches cm where cm.tournament_id=p_id and cm.graph_version=t.graph_version
  and cm.room_id=r.id and r.status='open' and cm.result_type is null and cm.team_a is not null and cm.team_b is not null;
end $$;

create function public.resolve_competition_tie(p_tournament_id uuid,p_version bigint,p_group integer,p_order uuid[]) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments; s jsonb; teams uuid[]; target uuid; row_data jsonb; prior jsonb;
begin
 perform public.competition_lock();t:=public.competition_btc(p_tournament_id);
 if t.version is distinct from p_version then raise exception 'STALE_VERSION';end if;
 if t.state='COMPLETED' then raise exception 'TOURNAMENT_FINALIZED';end if;
 s:=public.competition_standings(t.id,p_group);
 if not (s->>'complete')::boolean or not (s->>'unresolved')::boolean then raise exception 'NO_UNRESOLVED_TIE';end if;
 select array_agg((r->>'team_id')::uuid order by (r->>'team_id')::uuid) into teams from jsonb_array_elements(s->'rows') r;
 if p_order is null or (select array_agg(x order by x) from unnest(p_order) x) is distinct from teams then raise exception 'INVALID_TIE_ORDER';end if;
 prior:=null;
 foreach target in array p_order loop
  select r into row_data from jsonb_array_elements(s->'rows') r where r->>'team_id'=target::text;
  if prior is not null and ((prior->>'points')::integer,(prior->>'difference')::integer,(prior->>'h2h')::integer)
   < ((row_data->>'points')::integer,(row_data->>'difference')::integer,(row_data->>'h2h')::integer)
  then raise exception 'TIE_ORDER_OVERRIDES_SCORE';end if;
  prior:=row_data;
 end loop;
 insert into public.competition_tie_orders values(t.id,p_group,p_order,auth.uid());
 update public.competition_tournaments set version=version+1 where id=t.id;
 perform public.competition_progress(t.id);
end $$;
do $$ declare p regprocedure;begin
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace
 and proname in ('competition_standings','competition_source','competition_progress','competition_rebuild_resolution','resolve_competition_tie') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
 end loop;
end $$;
grant execute on function public.resolve_competition_tie(uuid,bigint,integer,uuid[]) to authenticated;
commit;
