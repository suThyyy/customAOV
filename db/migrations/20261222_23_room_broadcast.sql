-- Explicitly published snapshots. No subscription to room tables, no anonymous table grants.
begin;
create table public.room_broadcasts(
 room_id uuid primary key references public.rooms(id) on delete cascade,
 link uuid unique, frame jsonb, revision bigint not null default 0
);
alter table public.room_broadcasts enable row level security;
revoke all on public.room_broadcasts from public,anon,authenticated,service_role;

create function public.read_broadcast(p_link uuid) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select frame from public.room_broadcasts where link=p_link
$$;

create function public.control_broadcast(p_room uuid,p_op text,p_scene text,p_revision bigint,p_expected jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; b public.room_broadcasts; s public.room_series; g public.series_games;
 cup jsonb; names jsonb; players jsonb; lines jsonb; preview jsonb; detail jsonb;
begin
 perform public.require_room_organizer(p_room);
 -- Serialize the first publish too, before a broadcast row exists.
 select * into strict r from public.rooms where id=p_room for update;
 if r.host_user_id is distinct from auth.uid() or r.lifecycle_contract_version<>2
 then raise exception 'Host required' using errcode='42501'; end if;
 if p_op is null or p_op not in ('preview','publish','off','revoke','rotate') or p_scene is null or
 p_scene not in ('wait','lineup','live','win','bracket','ranking','champion','break','overlay')
 then raise exception 'INVALID_SCENE'; end if;
 select * into b from public.room_broadcasts where room_id=r.id for update;
 if p_op<>'preview' and p_revision is distinct from coalesce(b.revision,0) then raise exception 'STALE'; end if;
 if r.competition_tournament_id is not null then
  cup:=public.read_competition(r.competition_tournament_id,null);
  detail:=public.read_competition_room(r.id);
  if (detail->>'can_manage')::boolean is not true then raise exception 'BTC required' using errcode='42501'; end if;
  select jsonb_object_agg(x->>'team_id',x->>'team_name') into names from jsonb_array_elements(cup->'registrations') x;
  if p_scene='bracket' then
   select jsonb_agg(concat_ws(' · ',x->>'node_id',coalesce(names->>(x->>'team_a'),'—'),
     concat(x->>'score_a',' – ',x->>'score_b'),coalesce(names->>(x->>'team_b'),'—')) order by x->>'node_id')
   into lines from jsonb_array_elements(cup->'matches') x;
  elsif p_scene='ranking' then
   select jsonb_agg(concat('Bảng ',z->>'group',' · ',names->>(x->>'team_id'),' · ',x->>'points',' điểm') order by z->>'group',pos)
   into lines from jsonb_array_elements(cup->'standings') z cross join lateral
    jsonb_array_elements(z->'standing'->'rows') with ordinality as rows_data(x,pos);
  elsif p_scene='champion' and cup->>'champion_team_id' is not null then
   lines:=jsonb_build_array(names->>(cup->>'champion_team_id'));
  end if;
 end if;
 select * into s from public.room_series where room_id=r.id and round_no=r.current_round_no;
 select * into g from public.series_games where series_id=s.id and cancelled_at is null order by game_no desc limit 1;
 if p_scene not in ('lineup','live','win') then
  players:='[]'::jsonb;
 elsif detail is not null and r.phase_v2 in ('OPEN','PREPARING','BETWEEN_GAMES') and p_scene='lineup' then
  select jsonb_agg(jsonb_build_object('name',p->>'display_name','side',p->>'side') order by l->>'side',l->>'slot')
   into players from jsonb_array_elements(detail->'preparation'->'players') l
   join jsonb_array_elements(detail->'live_roster') p on p->>'account_id'=l->>'account_id' and p->>'side'=l->>'side';
 elsif r.phase_v2='PREPARING' and p_scene='lineup' then
  select jsonb_agg(jsonb_build_object('name',m.display_name,'side',p.team) order by p.slot) into players
   from public.room_current_players p join public.room_members m on m.id=p.member_id where p.room_id=r.id and p.team is not null;
 else
  select jsonb_agg(jsonb_build_object('name',p.display_name,'side',p.team,'hero',a->>'hero','lane',a->>'lane') order by p.slot)
   into players from public.game_players p left join lateral jsonb_array_elements(g.assignments) a on a->>'member_id'=p.member_id::text
   where p.game_id=g.id;
 end if;
 preview:=jsonb_build_object('scene',p_scene,'title',r.room_name,'bo',coalesce(r.best_of,1),
  'a',coalesce(names->>r.competition_team_a_id::text,'Đội xanh'),'b',coalesce(names->>r.competition_team_b_id::text,'Đội đỏ'),
  'blue',coalesce((detail->'official_score'->>'a')::integer,s.blue_wins,0),
  'red',coalesce((detail->'official_score'->>'b')::integer,s.red_wins,0),
  'game',(select count(*) from public.series_games where series_id=s.id and cancelled_at is null),
  'winner',g.winner,'players',coalesce(players,'[]'),'lines',coalesce(lines,'[]'));
 if (p_scene='live' and r.phase_v2<>'IN_GAME') or (p_scene='win' and g.winner is null)
 or (p_scene in ('bracket','ranking','champion') and lines is null) or (p_scene='lineup' and players is null)
 then preview:=null; end if;
 if p_op<>'preview' then
  if p_op='publish' and (preview is null or preview is distinct from p_expected) then raise exception 'STALE'; end if;
  insert into public.room_broadcasts(room_id,link,frame,revision) values(r.id,
    case p_op when 'revoke' then null when 'rotate' then gen_random_uuid() when 'publish' then coalesce(b.link,gen_random_uuid()) else b.link end,
    case when p_op='publish' then preview end,coalesce(b.revision,0)+1)
  on conflict(room_id) do update set link=excluded.link,frame=excluded.frame,revision=excluded.revision returning * into b;
 end if;
 return jsonb_build_object('preview',preview,'live',b.frame,'link',b.link,'revision',coalesce(b.revision,0));
end $$;
revoke all on function public.read_broadcast(uuid),public.control_broadcast(uuid,text,text,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.read_broadcast(uuid) to anon,authenticated;
grant execute on function public.control_broadcast(uuid,text,text,bigint,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
