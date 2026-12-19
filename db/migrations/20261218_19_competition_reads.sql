begin;
do $$ begin if current_user<>'postgres' then raise exception 'Reviewed postgres operator required';end if;end $$;
create function public.read_competition_teams(p_community_id uuid,p_team_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_require_uid(); role_name text;
begin
 role_name:=public.community_role(p_community_id,me);
 if role_name is null or not exists(select from public.communities where id=p_community_id and deleted_at is null) then raise exception 'NOT_MEMBER';end if;
 return jsonb_build_object('teams',coalesce((select jsonb_agg(to_jsonb(t)||jsonb_build_object('capacity',10,
  'can_manage',t.captain_id=me,'members',coalesce((select jsonb_agg(public.community_person(m.account_id)||
   jsonb_build_object('account_id',m.account_id,'captain',m.account_id=t.captain_id,'joined_at',m.joined_at)
   order by m.joined_at,m.account_id) from public.competition_team_members m where m.team_id=t.id),'[]')) order by t.name,t.id)
  from public.competition_teams t where t.community_id=p_community_id and t.deleted_at is null and (p_team_id is null or t.id=p_team_id)),'[]'),
  'requests',coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at,r.id) from public.competition_team_requests r
   where r.community_id=p_community_id and (r.requester_id=me or role_name in ('owner','admin'))),'[]'));
end $$;

create function public.search_competition_members(p_team_id uuid,p_query text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare t public.competition_teams;me uuid:=public.community_require_uid();
begin
 select * into t from public.competition_teams where id=p_team_id and deleted_at is null;
 if not found or t.captain_id<>me then raise exception 'NOT_CAPTAIN';end if;
 return coalesce((select jsonb_agg(x.person) from (select public.community_person(m.user_id)||jsonb_build_object(
   'account_id',m.user_id,'current_team_id',(select team_id from public.competition_team_members where community_id=t.community_id and account_id=m.user_id)) person
  from public.community_members m where m.community_id=t.community_id
  and (m.user_id::text=coalesce(p_query,'') or public.community_person(m.user_id)->>'display_name' ilike '%'||coalesce(p_query,'')||'%'
   or public.community_person(m.user_id)->>'handle' ilike '%'||coalesce(p_query,'')||'%')
  order by m.user_id limit 50) x),'[]');
end $$;

create function public.read_competition(p_tournament_id uuid default null,p_community_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_uid();t public.competition_tournaments;result jsonb:='[]';entry jsonb;regs jsonb;
begin
 for t in select * from public.competition_tournaments where (p_tournament_id is null or id=p_tournament_id)
   and (p_community_id is null or community_id=p_community_id) and (state<>'DRAFT' or btc_id=me) order by created_at desc,id loop
  entry:=(to_jsonb(t)-'invite_hash')||jsonb_build_object('can_manage',coalesce(t.btc_id=me,false));
  if p_tournament_id is not null then
   select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'team_id',r.team_id,
    'team_name',case when t.state='COMPLETED' then r.team_name else ct.name end,
    'team_logo',case when t.state='COMPLETED' then r.team_logo else ct.logo end,
    'status',r.status,'roster',case
    when t.btc_id=me or public.community_role(ct.community_id,me) is not null then
     case when t.state='COMPLETED' then coalesce(r.historical_roster,'[]') else
      coalesce((select jsonb_agg(public.community_person(m.account_id)||jsonb_build_object('account_id',m.account_id,
       'captain',m.account_id=ct.captain_id)) from public.competition_team_members m where m.team_id=r.team_id),'[]') end
    else '[]'::jsonb end,'captain_id',case when t.state='COMPLETED' then
     (select (h->>'account_id')::uuid from jsonb_array_elements(r.historical_roster) h where (h->>'captain')::boolean limit 1)
     when ct.deleted_at is null then ct.captain_id else null end)), '[]')
   into regs from public.competition_registrations r join public.competition_teams ct on ct.id=r.team_id
    where r.tournament_id=t.id and (r.status='approved' or t.btc_id=me or ct.captain_id=me);
   entry:=entry||jsonb_build_object('registrations',regs,'matches',coalesce((select jsonb_agg(to_jsonb(m) order by m.node_id)
    from public.competition_matches m where m.tournament_id=t.id and t.graph is not null and m.graph_version=t.graph_version),'[]'),
    'standings',coalesce((select jsonb_agg(jsonb_build_object('group',g->'id','standing',public.competition_standings(t.id,(g->>'id')::integer)))
     from jsonb_array_elements(t.graph->'groups') g),'[]'));
  end if;
  result:=result||jsonb_build_array(entry);
 end loop;
 if p_tournament_id is not null then
  if jsonb_array_length(result)=0 then raise exception 'NOT_FOUND';end if;
  return result->0;
 end if;
 return result;
end $$;

create function public.read_competition_room(p_room_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms;m public.competition_matches;t public.competition_tournaments; me uuid:=public.community_require_uid();
begin
 select * into r from public.rooms where id=p_room_id;
 if not found or r.competition_tournament_id is null then raise exception 'NOT_FOUND';end if;
 select * into strict t from public.competition_tournaments where id=r.competition_tournament_id;
 select * into strict m from public.competition_matches where tournament_id=t.id and node_id=r.competition_node_id;
 if me<>t.btc_id and not exists(select from public.competition_team_members where account_id=me and team_id in (m.team_a,m.team_b))
  and not public.huy9_can_access_room(r.id) then raise exception 'NOT_ALLOWED';end if;
 return jsonb_build_object('room_id',r.id,'version',r.version,'phase',r.phase_v2,'can_manage',t.btc_id=me,
  'match',to_jsonb(m),'locked',t.locked_at is not null,
  'live_roster',coalesce((select jsonb_agg(public.community_person(tm.account_id)||jsonb_build_object('account_id',tm.account_id,
   'side',case when tm.team_id=m.team_a then 'a' else 'b' end))
   from public.competition_team_members tm
   where tm.team_id in (m.team_a,m.team_b)),'[]'),
  'preparation',jsonb_build_object('editable',coalesce(t.btc_id=me and m.finalized_at is null
   and r.status='open' and t.graph is not null and m.graph_version=t.graph_version
   and r.phase_v2 in ('OPEN','PREPARING','BETWEEN_GAMES') and m.team_a is not null and m.team_b is not null
   and r.competition_team_a_id=m.team_a and r.competition_team_b_id=m.team_b,false),
   'players',coalesce((select jsonb_agg(to_jsonb(l) order by l.side,l.slot) from public.competition_lineups l
    join public.competition_team_members tm on tm.account_id=l.account_id
     and tm.team_id=case l.side when 'a' then m.team_a else m.team_b end where l.room_id=r.id),'[]')),
  'actual_score',jsonb_build_object('a',(select count(*) from public.series_games g where g.series_id=m.series_id
    and g.ended_at is not null and g.cancelled_at is null and g.winner='a'),
   'b',(select count(*) from public.series_games g where g.series_id=m.series_id
    and g.ended_at is not null and g.cancelled_at is null and g.winner='b')),
  'official_score',jsonb_build_object('a',m.score_a,'b',m.score_b,'result_type',m.result_type),
  -- Reuse Core authorization and sealed snapshots. Eligible reserves do not
  -- acquire Game/lobby access merely by appearing in the live Team roster.
  'can_read_games',public.huy9_can_access_room(r.id),
  'active_game',case when public.huy9_can_access_room(r.id) then
   (select public.read_game_detail_v2(g.id) from public.series_games g where g.series_id=m.series_id and g.ended_at is null) else null end,
  'completed_games',case when public.huy9_can_access_room(r.id) then coalesce((select jsonb_agg(public.read_game_detail_v2(g.id) order by g.game_no)
   from public.series_games g where g.series_id=m.series_id and g.ended_at is not null and g.cancelled_at is null),'[]') else '[]'::jsonb end,
  'cancelled_games',case when public.huy9_can_access_room(r.id) then coalesce((select jsonb_agg(public.read_game_detail_v2(g.id) order by g.game_no)
   from public.series_games g where g.series_id=m.series_id and g.cancelled_at is not null),'[]') else '[]'::jsonb end);
end $$;

create function public.read_competition_achievements(p_account_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 perform public.community_require_uid();
 return coalesce((select jsonb_agg(to_jsonb(a) order by earned_at desc,tournament_id) from public.competition_achievements a where account_id=p_account_id),'[]');
end $$;

create function public.validate_competition_invitation(p_tournament_id uuid,p_token text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public,extensions as $$
declare t public.competition_tournaments;
begin
 perform public.community_require_uid();
 select * into t from public.competition_tournaments where id=p_tournament_id and scope='INVITATION' and state='REGISTRATION_OPEN'
  and invite_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex');
 if not found then raise exception 'INVALID_INVITATION';end if;
 return jsonb_build_object('tournament_id',t.id,'name',t.name,'confirmation_required',true);
end $$;
do $$ declare p regprocedure;begin
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace
 and proname in ('read_competition_teams','search_competition_members','read_competition','read_competition_room','read_competition_achievements','validate_competition_invitation') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
  execute format('grant execute on function %s to authenticated',p);
 end loop;
end $$;
grant execute on function public.read_competition(uuid,uuid) to anon;
commit;
