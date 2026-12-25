begin;
create table public.broadcast_v2_channels (
 id uuid primary key default gen_random_uuid(), kind text not null check(kind in ('room','tournament')),
 room_id uuid unique references public.rooms(id) on delete cascade,
 tournament_id uuid unique references public.competition_tournaments(id) on delete cascade,
 status text not null default 'active' check(status in ('active','ended')),
 revision bigint not null default 0, grant_id uuid unique,
 context jsonb, presentation jsonb, published_source text,
 published_roster jsonb, published_score jsonb, published_result jsonb,
 check ((kind='room' and room_id is not null and tournament_id is null) or
        (kind='tournament' and tournament_id is not null and room_id is null))
);
create index broadcast_v2_grant on public.broadcast_v2_channels(grant_id) where grant_id is not null;
create table public.broadcast_v2_drafts (
 channel_id uuid not null references public.broadcast_v2_channels(id) on delete cascade,
 actor_id uuid not null, game_ref text not null, version integer not null default 0,
 slots jsonb not null default '[]', updated_at timestamptz not null default clock_timestamp(),
 primary key(channel_id,actor_id,game_ref)
);
create table public.broadcast_v2_commands (
 command_id uuid primary key, channel_id uuid not null references public.broadcast_v2_channels(id) on delete cascade,
 actor_id uuid not null, request jsonb not null,
 action text not null, context jsonb, revision bigint not null, created_at timestamptz not null default clock_timestamp()
);
create table public.broadcast_v2_presence (
 channel_id uuid not null references public.broadcast_v2_channels(id) on delete cascade,
 grant_id uuid not null, client_id uuid not null, rendered_revision bigint not null, state text not null,
 last_seen_at timestamptz not null default clock_timestamp(), primary key(channel_id,client_id)
);
do $$ declare n text; begin
 foreach n in array array['broadcast_v2_channels','broadcast_v2_drafts','broadcast_v2_commands','broadcast_v2_presence'] loop
  execute format('alter table public.%I enable row level security',n);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',n);
 end loop;
end $$;

create function public.broadcast_v2_transfer_draft() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 insert into public.broadcast_v2_drafts(channel_id,actor_id,game_ref,version,slots,updated_at)
 select d.channel_id,d.actor_id,new.id::text||':1',d.version,d.slots,d.updated_at
 from public.broadcast_v2_drafts d join public.broadcast_v2_channels c on c.id=d.channel_id
 where (c.room_id=new.room_id or c.tournament_id=(select competition_tournament_id from public.rooms where id=new.room_id))
  and d.game_ref=new.room_id::text||':r'||new.round_no||':1'
 on conflict(channel_id,actor_id,game_ref) do nothing;
 return new;
end $$;
create trigger broadcast_v2_draft_series after insert on public.room_series
for each row execute function public.broadcast_v2_transfer_draft();

create function public.broadcast_v2_authorize(p_channel uuid) returns public.broadcast_v2_channels
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; r public.rooms;
begin
 if auth.uid() is null or auth.role()<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'FORBIDDEN' using errcode='42501'; end if;
 select * into c from public.broadcast_v2_channels where id=p_channel;
 if not found then raise exception 'NOT_FOUND'; end if;
 if c.kind='room' then
  perform public.require_room_organizer(c.room_id);
  select * into r from public.rooms where id=c.room_id;
  if r.host_user_id is distinct from auth.uid() or r.competition_tournament_id is not null then
   raise exception 'FORBIDDEN' using errcode='42501'; end if;
 else
  if not exists(select from public.competition_tournaments where id=c.tournament_id and btc_id=auth.uid()) then
   raise exception 'FORBIDDEN' using errcode='42501'; end if;
 end if;
 return c;
end $$;

create function public.broadcast_v2_editing(p_channel uuid,p_room uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; r public.rooms; s public.room_series; g public.series_games;
 m public.competition_matches; a text; b text; w_a integer; w_b integer; n integer; ref text;
 members jsonb; waiting jsonb; d public.broadcast_v2_drafts; result jsonb; draft jsonb; seeded jsonb;
begin
 select * into c from public.broadcast_v2_channels where id=p_channel;
 if c.kind='room' then p_room:=c.room_id; end if;
 if p_room is null then return null; end if;
 select * into r from public.rooms where id=p_room;
 if not found or (c.kind='tournament' and r.competition_tournament_id is distinct from c.tournament_id) then
  raise exception 'FORBIDDEN' using errcode='42501'; end if;
 select * into s from public.room_series where room_id=r.id and round_no=r.current_round_no;
 select * into g from public.series_games where series_id=s.id and cancelled_at is null order by game_no desc limit 1;
 if s.id is null then n:=1; ref:=r.id::text||':r'||(r.current_round_no+case when r.phase_v2='OPEN' then 1 else 0 end)||':1';
 else
  n:=case when g.id is null then coalesce((select planned_game_no from public.room_game_preparations
   where room_id=r.id and series_id=s.id and state='draft'),
   (select max(game_no)+1 from public.series_games where series_id=s.id),1)
   when g.ended_at is null or s.complete then g.game_no else (select max(game_no)+1 from public.series_games where series_id=s.id) end;
  ref:=s.id::text||':'||n;
 end if;
 if c.kind='tournament' then
  select * into m from public.competition_matches where tournament_id=c.tournament_id and room_id=r.id;
  if not found or m.node_id is distinct from r.competition_node_id or m.graph_version is distinct from
   (select graph_version from public.competition_tournaments where id=c.tournament_id) or
   m.team_a is distinct from r.competition_team_a_id or m.team_b is distinct from r.competition_team_b_id then
   raise exception 'FORBIDDEN' using errcode='42501'; end if;
  select team_name into a from public.competition_registrations where tournament_id=c.tournament_id and team_id=m.team_a;
  select team_name into b from public.competition_registrations where tournament_id=c.tournament_id and team_id=m.team_b;
  w_a:=m.score_a; w_b:=m.score_b;
 else
  a:='Đội xanh'; b:='Đội đỏ';
  w_a:=s.blue_wins; w_b:=s.red_wins;
 end if;
 if c.kind='tournament' and m.result_type='FORFEIT' and m.winner_id is not null then
  result:=jsonb_build_object('context',jsonb_build_object('roomId',r.id,'gameRef',ref),
   'gameNumber',null,'status','series_won','winner',case when m.winner_id=m.team_a then 'a' else 'b' end);
 elsif g.id is not null then
  result:=jsonb_build_object('context',jsonb_build_object('roomId',r.id,'gameRef',s.id::text||':'||g.game_no),
   'gameNumber',(select count(*) from public.series_games where series_id=s.id and game_no<=g.game_no and cancelled_at is null));
  if g.ended_at is not null and g.winner is not null then
   result:=result||jsonb_build_object('status',case when c.kind='tournament' and m.finalized_at is not null and m.winner_id is not null
    then 'series_won' when r.room_mode<>'NORMAL' and
    (s.complete and greatest(s.blue_wins,s.red_wins)>s.best_of/2) then 'series_won' else 'game_won' end,
    'winner',case when c.kind='tournament' and m.finalized_at is not null and m.winner_id is not null then
     case when m.winner_id=m.team_a then 'a' else 'b' end else g.winner end);
  else result:=result||'{"status":"pending"}'::jsonb; end if;
 else result:=null; end if;
 if g.id is not null and g.game_no=n and g.ended_at is null then
  if c.kind='tournament' then
   select coalesce(jsonb_agg(jsonb_build_object('memberId',rm.user_id,'side',p.team,'slot',p.slot,'name',p.display_name) order by p.slot),'[]'::jsonb)
   into members from public.game_players p join public.room_members rm on rm.id=p.member_id where p.game_id=g.id;
  else
   select coalesce(jsonb_agg(jsonb_build_object('memberId',p.member_id,'side',p.team,'slot',p.slot,'name',p.display_name) order by p.slot),'[]'::jsonb)
   into members from public.game_players p where p.game_id=g.id;
  end if;
 elsif c.kind='tournament' then
  select coalesce(jsonb_agg(jsonb_build_object('memberId',l.account_id,'side',l.side,'slot',l.slot+case l.side when 'b' then 5 else 0 end,'name',left(coalesce(public.community_person(l.account_id)->>'display_name','Player'),40)) order by l.side,l.slot),'[]'::jsonb)
  into members from public.competition_lineups l where l.room_id=r.id;
 else
  select coalesce(jsonb_agg(jsonb_build_object('memberId',p.member_id,'side',p.team,'slot',p.slot,'name',rm.display_name) order by p.slot),'[]'::jsonb)
  into members from public.room_current_players p join public.room_members rm on rm.id=p.member_id
   where p.room_id=r.id and p.team is not null;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('name',z.display_name) order by z.ord),'[]'::jsonb)
 into waiting from (
  select rm.display_name, p.slot::bigint as ord from public.room_current_players p
   join public.room_members rm on rm.id=p.member_id where p.room_id=r.id and p.team is null
  union all
  select rm.display_name, 1000000+q.queue_seq from public.room_queue_entries q
   join public.room_members rm on rm.id=q.member_id where q.room_id=r.id and q.status='waiting'
 ) z;
 select * into d from public.broadcast_v2_drafts where channel_id=c.id and actor_id=auth.uid() and game_ref=ref;
 if d.channel_id is null then
  select coalesce(jsonb_agg(jsonb_build_object('memberId',p->>'memberId','lane',a.value->>'lane','hero',a.value->>'hero')
   order by (p->>'slot')::integer),'[]'::jsonb) into seeded
  from jsonb_array_elements(members) p left join lateral
   (select value from jsonb_array_elements(case when g.game_no=n then coalesce(g.assignments,'[]'::jsonb) else '[]'::jsonb end)
    where value->>'member_id'=case when c.kind='tournament' then
     (select rm.id::text from public.room_members rm where rm.room_id=r.id and rm.user_id=(p->>'memberId')::uuid limit 1)
     else p->>'memberId' end limit 1) a on true;
 else seeded:=d.slots; end if;
 draft:=jsonb_build_object('gameRef',ref,'version',coalesce(d.version,0),'slots',coalesce(seeded,'[]'::jsonb),'updatedAt',d.updated_at);
 return jsonb_build_object('context',jsonb_build_object('roomId',r.id,'gameRef',ref),
  'roundLabel',case when c.kind='tournament' then m.node_id else null end,
  'mode',coalesce(r.room_mode,'COMPETITIVE'),'bestOf',case when r.room_mode='NORMAL' then null else coalesce(s.best_of,m.best_of,r.best_of,1) end,
  'gameNumber',case when s.id is null then 1 else
   (select count(*)+1 from public.series_games where series_id=s.id and game_no<n and cancelled_at is null) end,
  'teams',jsonb_build_object('a',jsonb_build_object('label',coalesce(a,'Đội xanh'),'wins',case when r.room_mode='NORMAL' then null else coalesce(w_a,0) end),
  'b',jsonb_build_object('label',coalesce(b,'Đội đỏ'),'wins',case when r.room_mode='NORMAL' then null else coalesce(w_b,0) end)),
  'members',members,'waiting',waiting,'result',result,'draft',draft);
end $$;

create function public.broadcast_v2_result_at(p_channel uuid,p_context jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; s public.room_series; g public.series_games;
 m public.competition_matches; room uuid; series uuid; game_number integer;
begin
 select * into c from public.broadcast_v2_channels where id=p_channel;
 room:=(p_context->>'roomId')::uuid;
 if c.kind='tournament' then
  select * into m from public.competition_matches where tournament_id=c.tournament_id and room_id=room;
  if m.result_type='FORFEIT' and m.winner_id is not null then
   return jsonb_build_object('status','series_won','winner',case when m.winner_id=m.team_a then 'a' else 'b' end);
  end if;
 end if;
 series:=split_part(p_context->>'gameRef',':',1)::uuid;
 select * into s from public.room_series where id=series and room_id=room;
 if not found then return '{"status":"pending"}'::jsonb; end if;
 game_number:=split_part(p_context->>'gameRef',':',2)::integer;
 select * into g from public.series_games where series_id=s.id and game_no=game_number and cancelled_at is null;
 if g.id is null or g.ended_at is null or g.winner is null then return '{"status":"pending"}'::jsonb; end if;
 return jsonb_build_object('status',case when (select room_mode from public.rooms where id=room)<>'NORMAL'
  and (select count(*) from public.series_games past where past.series_id=s.id and past.game_no<=g.game_no
   and past.cancelled_at is null and past.ended_at is not null and past.winner=g.winner)>s.best_of/2
  then 'series_won' else 'game_won' end,'winner',g.winner);
end $$;

create function public.broadcast_v2_state(p_channel uuid,p_room uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; editing jsonb; published_edit jsonb; matches jsonb; outputs jsonb;
 label text; stale text; scene text; current_result jsonb; current_context jsonb; same_game boolean;
begin
 c:=public.broadcast_v2_authorize(p_channel);
 if c.kind='tournament' and p_room is not null and not exists
  (select from public.rooms where id=p_room and competition_tournament_id=c.tournament_id) then
  raise exception 'FORBIDDEN' using errcode='42501'; end if;
 if c.kind='room' then editing:=public.broadcast_v2_editing(c.id,c.room_id);
 elsif p_room is not null then editing:=public.broadcast_v2_editing(c.id,p_room); end if;
 if c.context is not null then
  begin published_edit:=public.broadcast_v2_editing(c.id,(c.context->>'roomId')::uuid);
  exception when others then published_edit:=null; end;
 end if;
 scene:=c.presentation->>'scene';
 if c.presentation is not null and (c.presentation->>'expiresAt' is null or
  (c.presentation->>'expiresAt')::timestamptz>clock_timestamp()) then
  current_context:=published_edit->'context';
  if scene='RESULT_FRAME' then
   begin current_result:=public.broadcast_v2_result_at(c.id,c.context);
   exception when others then current_result:=null; end;
   if c.published_result is distinct from current_result then stale:='RESULT'; end if;
  end if;
  if stale is null and c.published_score is distinct from
   jsonb_build_object('teams',published_edit->'teams','bestOf',published_edit->'bestOf') then stale:='SCORE'; end if;
  if stale is null and scene<>'RESULT_FRAME' and c.context is distinct from current_context then
   same_game:=false;
   begin
    select exists(select from public.room_series s where s.room_id=(c.context->>'roomId')::uuid
     and s.id=split_part(current_context->>'gameRef',':',1)::uuid
     and c.context->>'gameRef'=s.room_id::text||':r'||s.round_no||':1'
     and current_context->>'gameRef'=s.id::text||':1') into same_game;
   exception when others then same_game:=false; end;
   if not same_game then stale:='SCORE'; end if;
  end if;
  if stale is null and scene in ('WAITING','LINEUP') and c.published_roster is distinct from
   (case when scene='WAITING' then jsonb_build_object('members',published_edit->'members','waiting',published_edit->'waiting')
    else published_edit->'members' end) then stale:='ROSTER'; end if;
 end if;
 if c.kind='room' then select room_name into label from public.rooms where id=c.room_id;
 else select name into label from public.competition_tournaments where id=c.tournament_id; end if;
 if c.kind='tournament' then
  select coalesce(jsonb_agg(jsonb_build_object('roomId',m.room_id,'nodeId',m.node_id,'label',m.node_id,
   'teamA',a.team_name,'teamB',b.team_name,'bestOf',m.best_of,'finalized',m.finalized_at is not null) order by m.node_id),'[]'::jsonb)
  into matches from public.competition_matches m left join public.competition_registrations a
   on a.tournament_id=m.tournament_id and a.team_id=m.team_a
   left join public.competition_registrations b on b.tournament_id=m.tournament_id and b.team_id=m.team_b
   where m.tournament_id=c.tournament_id;
 else matches:='[]'::jsonb; end if;
 select coalesce(jsonb_agg(jsonb_build_object('clientId',client_id,'lastSeenAt',last_seen_at,
  'renderedRevision',rendered_revision,'state',state) order by last_seen_at desc),'[]'::jsonb)
 into outputs from public.broadcast_v2_presence where channel_id=c.id and grant_id=c.grant_id
  and last_seen_at>clock_timestamp()-interval '60 seconds';
 return jsonb_build_object('serverNow',clock_timestamp(),'channel',jsonb_build_object('id',c.id,'kind',c.kind,
  'label',label,'status',c.status,'revision',c.revision,'grant',c.grant_id),
  'editing',editing,'matches',matches,'published',case when c.context is null then null else
   jsonb_build_object('context',c.context,'presentation',c.presentation,'replayPresentationId',
    case when c.presentation->>'scene'='LINEUP' and c.context=published_edit->'context' then c.presentation->>'presentationId' end,
    'stale',stale) end,'outputs',outputs);
end $$;

create function public.open_broadcast_v2(p_room uuid,p_tournament uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; t public.competition_tournaments; c uuid;
begin
 if (p_room is null)=(p_tournament is null) then raise exception 'INVALID_REQUEST'; end if;
 if p_room is not null then
  perform public.require_room_organizer(p_room);
  select * into r from public.rooms where id=p_room for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if r.host_user_id is distinct from auth.uid() then raise exception 'FORBIDDEN' using errcode='42501'; end if;
  if r.competition_tournament_id is not null then
   raise exception 'ROOM_IN_TOURNAMENT' using detail=jsonb_build_object('tournamentId',r.competition_tournament_id)::text; end if;
  insert into public.broadcast_v2_channels(kind,room_id) values('room',r.id)
   on conflict(room_id) do update set room_id=excluded.room_id returning id into c;
 else
  if auth.uid() is null or auth.role()<>'authenticated' or public.huy9_is_anonymous_session() then
   raise exception 'FORBIDDEN' using errcode='42501'; end if;
  select * into t from public.competition_tournaments where id=p_tournament for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if t.btc_id is distinct from auth.uid() then raise exception 'FORBIDDEN' using errcode='42501'; end if;
  insert into public.broadcast_v2_channels(kind,tournament_id) values('tournament',t.id)
   on conflict(tournament_id) do update set tournament_id=excluded.tournament_id returning id into c;
 end if;
 return public.broadcast_v2_state(c,null);
end $$;

create function public.read_broadcast_control_v2(p_channel uuid,p_room uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
begin return public.broadcast_v2_state(p_channel,p_room); end $$;

create function public.save_broadcast_draft_v2(p_channel uuid,p_draft jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; d public.broadcast_v2_drafts; e jsonb; slots jsonb; item jsonb; ref text; invalid_members jsonb;
 draft_room uuid; match_row public.competition_matches; room_row public.rooms;
begin
 c:=public.broadcast_v2_authorize(p_channel);
 if jsonb_typeof(p_draft) is distinct from 'object' or length(p_draft::text)>12000 or
  jsonb_typeof(p_draft->'slots') is distinct from 'array' or jsonb_array_length(p_draft->'slots')>10 or
  jsonb_typeof(p_draft->'version') is distinct from 'number' then raise exception 'INVALID_REQUEST'; end if;
 ref:=p_draft->>'gameRef';
 if ref is null or ref !~ '^[0-9a-fA-F-]{36}:(r[0-9]+:)?[0-9]+$' or
  (p_draft->>'version') is null or (p_draft->>'version') !~ '^[0-9]{1,9}$' then raise exception 'INVALID_REQUEST'; end if;
 begin perform split_part(ref,':',1)::uuid;
 exception when others then raise exception 'INVALID_REQUEST'; end;
 draft_room:=case when c.kind='room' then c.room_id else
  coalesce((select rs.room_id from public.room_series rs where rs.id=split_part(ref,':',1)::uuid),
   split_part(ref,':',1)::uuid) end;
 if c.kind='tournament' then
  perform 1 from public.competition_tournaments where id=c.tournament_id for update;
  select * into match_row from public.competition_matches where tournament_id=c.tournament_id and room_id=draft_room for update;
  select * into room_row from public.rooms where id=draft_room for update;
  if match_row.room_id is null or room_row.id is null or room_row.competition_tournament_id is distinct from c.tournament_id
   or room_row.competition_node_id is distinct from match_row.node_id or
   room_row.competition_team_a_id is distinct from match_row.team_a or
   room_row.competition_team_b_id is distinct from match_row.team_b then
   raise exception 'FORBIDDEN' using errcode='42501'; end if;
 else
  perform public.require_room_organizer(c.room_id);
  perform 1 from public.rooms where id=c.room_id for update;
 end if;
 select * into c from public.broadcast_v2_channels where id=p_channel for update;
 c:=public.broadcast_v2_authorize(p_channel);
 if c.status='ended' then raise exception 'CHANNEL_ENDED'; end if;
 e:=public.broadcast_v2_editing(c.id,case when c.kind='room' then c.room_id else
  draft_room end);
 if e is null or e->'context'->>'gameRef' is distinct from ref then raise exception 'CONTEXT_CHANGED'; end if;
 slots:=p_draft->'slots';
 for item in select value from jsonb_array_elements(slots) loop
  if jsonb_typeof(item) is distinct from 'object' or item->>'memberId' is null then raise exception 'INVALID_REQUEST'; end if;
  begin perform (item->>'memberId')::uuid;
  exception when others then raise exception 'INVALID_REQUEST'; end;
  if jsonb_typeof(item) is distinct from 'object' or
   (item->>'lane' is not null and item->>'lane' not in ('top','jungle','mid','adc','support')) or
   length(coalesce(item->>'hero',''))>80 or
   (item->>'hero' is not null and not exists(select from public.series_hero_catalog where hero=item->>'hero')) then
   raise exception 'INVALID_LINEUP'; end if;
 end loop;
 if (select count(*)<>count(distinct x->>'memberId') from jsonb_array_elements(slots) x) then raise exception 'INVALID_LINEUP'; end if;
 select coalesce(jsonb_agg(x->>'memberId'),'[]'::jsonb) into invalid_members
 from jsonb_array_elements(slots) x where not exists(select from jsonb_array_elements(e->'members') y
  where y->>'memberId'=x->>'memberId');
 if jsonb_array_length(invalid_members)>0 then
  raise exception 'ROSTER_CHANGED' using detail=jsonb_build_object('memberIds',invalid_members)::text; end if;
 select * into d from public.broadcast_v2_drafts where channel_id=c.id and actor_id=auth.uid() and game_ref=ref;
 if coalesce(d.version,0)<>(p_draft->>'version')::integer then
  raise exception 'REVISION_CONFLICT' using detail=jsonb_build_object('revision',coalesce(d.version,0))::text; end if;
 insert into public.broadcast_v2_drafts(channel_id,actor_id,game_ref,version,slots)
 values(c.id,auth.uid(),ref,coalesce(d.version,0)+1,slots)
 on conflict(channel_id,actor_id,game_ref) do update set version=excluded.version,slots=excluded.slots,updated_at=clock_timestamp()
 returning * into d;
 return jsonb_build_object('gameRef',d.game_ref,'version',d.version,'slots',d.slots,'updatedAt',d.updated_at);
end $$;
create function public.preview_broadcast_v2(p_channel uuid,p_request jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; e jsonb; context jsonb; scene text; sides boolean; room uuid;
 base jsonb; payload jsonb; content jsonb; members jsonb; slots jsonb; issues jsonb:='[]'; warnings jsonb:='[]';
 item jsonb; dslot jsonb; draft jsonb; count_members integer; source text; label text; left_side text; right_side text;
begin
 c:=public.broadcast_v2_authorize(p_channel);
 if jsonb_typeof(p_request)<>'object' or length(p_request::text)>12000 then raise exception 'INVALID_REQUEST'; end if;
 context:=p_request->'context'; scene:=p_request->>'scene';
 if scene is null or scene not in ('WAITING','DRAFT_FRAME','LINEUP','IN_GAME','RESULT_FRAME') or
  jsonb_typeof(context) is distinct from 'object' or context->>'gameRef' is null or
  (p_request->>'layoutProfile') is null or
  (p_request->>'layoutProfile') not in ('safe-16x9','direct-16x9','cutout-16x9') or
  (scene='RESULT_FRAME' and p_request->>'layoutProfile'='cutout-16x9') or
  jsonb_typeof(p_request->'swapSides') is distinct from 'boolean' or
  jsonb_typeof(p_request->'showCountdown') is distinct from 'boolean' or
  p_request->'durationSeconds' is null or
  jsonb_typeof(p_request->'durationSeconds') not in ('number','null') or
  (p_request->'durationSeconds'<>'null'::jsonb and p_request->>'durationSeconds' not in ('5','10','20','30')) then
  raise exception 'INVALID_REQUEST'; end if;
 begin room:=(context->>'roomId')::uuid; perform split_part(context->>'gameRef',':',1)::uuid;
 exception when others then raise exception 'INVALID_REQUEST'; end;
 if room is null or context->>'gameRef' !~ '^[0-9a-fA-F-]{36}:(r[0-9]+:)?[0-9]+$' then
  raise exception 'INVALID_REQUEST'; end if;
 if c.kind='room' and context->>'roomId' is distinct from c.room_id::text then raise exception 'CONTEXT_CHANGED'; end if;
 if c.kind='room' then
  perform public.require_room_organizer(c.room_id);
  perform 1 from public.rooms where id=c.room_id for share;
 else
  perform 1 from public.competition_tournaments where id=c.tournament_id for share;
  perform 1 from public.competition_matches where tournament_id=c.tournament_id and room_id=room for share;
  perform 1 from public.rooms where id=room for share;
 end if;
 c:=public.broadcast_v2_authorize(p_channel);
 if c.kind='tournament' and not exists(select from public.rooms where id=room
  and competition_tournament_id=c.tournament_id) then raise exception 'FORBIDDEN' using errcode='42501'; end if;
 e:=public.broadcast_v2_editing(c.id,room);
 if scene='RESULT_FRAME' then
  if e->'result' is null or e->'result'->'context' is distinct from context then raise exception 'CONTEXT_CHANGED'; end if;
 else
  if e->'context' is distinct from context then raise exception 'CONTEXT_CHANGED'; end if;
 end if;
 sides:=(p_request->>'swapSides')::boolean;
 left_side:=case when sides then 'b' else 'a' end; right_side:=case when sides then 'a' else 'b' end;
 if c.kind='room' then select room_name into label from public.rooms where id=c.room_id;
 else select name into label from public.competition_tournaments where id=c.tournament_id; end if;
 base:=jsonb_build_object('eventLabel',label,'roundLabel',e->'roundLabel',
  'gameNumber',case when scene='RESULT_FRAME' then e->'result'->'gameNumber' else e->'gameNumber' end,
  'bestOf',e->'bestOf','blue',(e->'teams'->left_side)||'{"logoKey":null}'::jsonb,
  'red',(e->'teams'->right_side)||'{"logoKey":null}'::jsonb);
 members:=e->'members'; count_members:=jsonb_array_length(members);
 if scene='WAITING' then
  select coalesce(jsonb_agg(jsonb_build_object('key',md5(c.id::text||':waiting:'||ord),
   'side',case x->>'side' when left_side then 'blue' when right_side then 'red' else null end,
   'name',x->>'name') order by ord),'[]'::jsonb) into slots
   from jsonb_array_elements(members) with ordinality v(x,ord);
  if count_members=0 then
   select coalesce(jsonb_agg(jsonb_build_object('key',md5(c.id::text||':waiting:'||ord),
    'side',null,'name',x->>'name') order by ord),'[]'::jsonb) into slots
    from jsonb_array_elements(e->'waiting') with ordinality v(x,ord) where ord<=10;
  end if;
  payload:=base||jsonb_build_object('mode',case when count_members=0 then 'neutral' else 'teams' end,
   'capacity',10,'slots',slots,'reserveCount',case when count_members=0 then
    greatest(jsonb_array_length(e->'waiting')-10,0) else jsonb_array_length(e->'waiting') end);
 elsif scene='DRAFT_FRAME' then payload:=base||jsonb_build_object('layoutProfile',p_request->>'layoutProfile');
 elsif scene='IN_GAME' then payload:=base;
 elsif scene='RESULT_FRAME' then
  payload:=base||jsonb_build_object('layoutProfile',p_request->>'layoutProfile','result',
   case when e->'result'->>'status'='pending' then '{"status":"pending"}'::jsonb else
    jsonb_build_object('status',e->'result'->>'status','winner',
     case when e->'result'->>'winner'=left_side then 'blue' else 'red' end) end);
 else
  draft:=e->'draft'->'slots';
  if exists(select from jsonb_array_elements(draft) q where not exists
   (select from jsonb_array_elements(members) z where z->>'memberId'=q->>'memberId')) then
   select coalesce(jsonb_agg(jsonb_build_object('code','ROSTER_CHANGED','memberId',q->>'memberId')),'[]'::jsonb) into slots
   from jsonb_array_elements(draft) q where not exists
    (select from jsonb_array_elements(members) z where z->>'memberId'=q->>'memberId');
   issues:=issues||slots;
  end if;
  for item in select value from jsonb_array_elements(members) loop
   select value into dslot from jsonb_array_elements(draft) where value->>'memberId'=item->>'memberId';
   if dslot is null or dslot->>'lane' is null or dslot->>'hero' is null then
    issues:=issues||jsonb_build_array(jsonb_build_object('code','INCOMPLETE_LINEUP','memberId',item->>'memberId',
     'missing',case when dslot->>'lane' is null and dslot->>'hero' is null then '["lane","hero"]'::jsonb
      when dslot->>'lane' is null then '["lane"]'::jsonb else '["hero"]'::jsonb end)); end if;
   dslot:=null;
  end loop;
  if count_members<>10 or (select count(*) from jsonb_array_elements(members) x where x->>'side'='a')<>5 or
   (select count(*) from jsonb_array_elements(members) x where x->>'side'='b')<>5 then
   issues:=issues||'[{"code":"INCOMPLETE_LINEUP"}]'::jsonb; end if;
  if (select count(distinct x->>'hero')<count(*) from jsonb_array_elements(draft) x where x->>'hero' is not null) then
   warnings:=warnings||'"DUPLICATE_HERO"'::jsonb; end if;
  if exists(select from jsonb_array_elements(draft) x join jsonb_array_elements(members) m on m->>'memberId'=x->>'memberId'
   where x->>'lane' is not null group by m->>'side' having count(distinct x->>'lane')<count(*)) then
   warnings:=warnings||'"DUPLICATE_LANE"'::jsonb; end if;
  select coalesce(jsonb_agg(jsonb_build_object('key',md5(c.id::text||':'||(x->>'side')||':'||(x->>'slot')),
   'side',case when x->>'side'=left_side then 'blue' else 'red' end,'name',x->>'name',
   'lane',d.value->>'lane','hero',d.value->>'hero') order by x->>'side',(x->>'slot')::integer),'[]'::jsonb)
  into slots from jsonb_array_elements(members) x left join lateral
   (select value from jsonb_array_elements(draft) where value->>'memberId'=x->>'memberId' limit 1) d on true;
  payload:=base||jsonb_build_object('slots',slots,'durationSeconds',p_request->'durationSeconds',
   'showCountdown',p_request->'showCountdown','introSkipped',false);
 end if;
 content:=jsonb_build_object('scene',scene,'payload',payload);
 source:=md5(content::text||context::text||p_request::text||case when scene='LINEUP' then (e->'draft')::text else '' end);
 return jsonb_build_object('sourceVersion',source,'content',case when jsonb_array_length(issues)>0 then null else content end,
  'errors',issues,'warnings',warnings);
end $$;

create function public.command_broadcast_v2(p_channel uuid,p_command jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; old public.broadcast_v2_commands; action text; cmd_id uuid;
 preview jsonb; req jsonb; room uuid; result jsonb; edit jsonb; secs integer; expiry timestamptz; expected bigint;
 match_row public.competition_matches; room_row public.rooms;
begin
 c:=public.broadcast_v2_authorize(p_channel);
 if jsonb_typeof(p_command)<>'object' or length(p_command::text)>12000 then raise exception 'INVALID_REQUEST'; end if;
 begin cmd_id:=(p_command->>'commandId')::uuid; exception when others then raise exception 'INVALID_REQUEST'; end;
 action:=p_command->>'action';
 if cmd_id is null or action is null or action not in ('PUBLISH','REPLAY','SKIP_INTRO','HIDE','ISSUE_LINK','REVOKE_LINK','END','REOPEN') then
  raise exception 'INVALID_REQUEST'; end if;
 if action<>'HIDE' then
  begin expected:=(p_command->>'expectedRevision')::bigint;
  exception when others then raise exception 'INVALID_REQUEST'; end;
  if expected is null then raise exception 'INVALID_REQUEST'; end if;
 end if;
 if action='PUBLISH' then
  begin room:=(p_command->'context'->>'roomId')::uuid;
  exception when others then raise exception 'INVALID_REQUEST'; end;
  if room is null then raise exception 'INVALID_REQUEST'; end if;
 elsif c.kind='tournament' and c.context is not null and action in ('REPLAY','SKIP_INTRO') then
  room:=(c.context->>'roomId')::uuid;
 end if;
 if action<>'HIDE' then
  if c.kind='room' then
   perform public.require_room_organizer(c.room_id);
   select * into room_row from public.rooms where id=c.room_id for update;
  else
   perform 1 from public.competition_tournaments where id=c.tournament_id for update;
   if room is not null then
    select * into match_row from public.competition_matches
     where tournament_id=c.tournament_id and room_id=room for update;
    select * into room_row from public.rooms where id=room for update;
    if match_row.room_id is null or room_row.id is null or
     room_row.competition_tournament_id is distinct from c.tournament_id or
     room_row.competition_node_id is distinct from match_row.node_id or
     room_row.competition_team_a_id is distinct from match_row.team_a or
     room_row.competition_team_b_id is distinct from match_row.team_b or
     match_row.graph_version is distinct from (select graph_version from public.competition_tournaments where id=c.tournament_id) then
     raise exception 'FORBIDDEN' using errcode='42501'; end if;
   end if;
  end if;
 end if;
 select * into c from public.broadcast_v2_channels where id=p_channel for update;
 c:=public.broadcast_v2_authorize(p_channel);
 select * into old from public.broadcast_v2_commands where command_id=cmd_id;
 if found then
  if old.channel_id<>c.id or old.actor_id<>auth.uid() or old.request<>p_command then raise exception 'COMMAND_REUSED'; end if;
  return public.broadcast_v2_state(c.id,null);
 end if;
 if c.status='ended' and action not in ('REOPEN','HIDE') then raise exception 'CHANNEL_ENDED'; end if;
 if action<>'HIDE' and expected is distinct from c.revision then
  raise exception 'REVISION_CONFLICT' using detail=jsonb_build_object('revision',c.revision)::text; end if;
 if action<>'HIDE' and (select count(*) from public.broadcast_v2_commands b
   where b.channel_id=c.id and b.created_at>clock_timestamp()-interval '10 seconds' and b.action<>'HIDE')>=30 then
  raise exception 'RATE_LIMITED'; end if;
 if action='PUBLISH' then
  req:=p_command-'commandId'-'expectedRevision'-'action'-'sourceVersion';
  preview:=public.preview_broadcast_v2(c.id,req);
  if preview->'content'='null'::jsonb then
   if exists(select from jsonb_array_elements(preview->'errors') q where q->>'code'='ROSTER_CHANGED') then
    raise exception 'ROSTER_CHANGED' using detail=jsonb_build_object('memberIds',
     (select coalesce(jsonb_agg(q->>'memberId'),'[]'::jsonb) from jsonb_array_elements(preview->'errors') q
      where q->>'code'='ROSTER_CHANGED' and q->>'memberId' is not null))::text;
   end if;
   raise exception 'INCOMPLETE_LINEUP' using detail=jsonb_build_object('slots',
    (select coalesce(jsonb_agg(q- 'code'),'[]'::jsonb) from jsonb_array_elements(preview->'errors') q
     where q->>'memberId' is not null))::text;
  end if;
  if preview->>'sourceVersion' is distinct from p_command->>'sourceVersion' then raise exception 'SOURCE_CHANGED'; end if;
  if c.kind='tournament' then room:=(req->'context'->>'roomId')::uuid;
   if not exists(select from public.rooms where id=room and competition_tournament_id=c.tournament_id) then
    raise exception 'FORBIDDEN' using errcode='42501'; end if; end if;
  secs:=(req->>'durationSeconds')::integer;
  expiry:=case when req->>'scene'='LINEUP' and secs is not null then clock_timestamp()+make_interval(secs=>secs) end;
  c.context:=req->'context';
  c.presentation:=preview->'content'||jsonb_build_object('presentationId',gen_random_uuid(),
   'startsAt',clock_timestamp(),'expiresAt',expiry);
  c.published_source:=preview->>'sourceVersion';
  edit:=public.broadcast_v2_editing(c.id,room);
  c.published_roster:=case when req->>'scene'='WAITING' then
   jsonb_build_object('members',edit->'members','waiting',edit->'waiting') else edit->'members' end;
  c.published_score:=jsonb_build_object('teams',edit->'teams','bestOf',edit->'bestOf');
  c.published_result:=case when jsonb_typeof(edit->'result')='object'
   then ((edit->'result')-'context')-'gameNumber' end;
 elsif action='REPLAY' then
  if c.presentation is null or c.presentation->>'scene'<>'LINEUP' or
   c.presentation->>'presentationId' is distinct from p_command->>'presentationId' then raise exception 'NOTHING_TO_REPLAY'; end if;
  if c.context is distinct from (public.broadcast_v2_editing(c.id,(c.context->>'roomId')::uuid)->'context') then
   raise exception 'CONTEXT_CHANGED'; end if;
  secs:=(c.presentation->'payload'->>'durationSeconds')::integer;
  expiry:=case when secs is not null then clock_timestamp()+make_interval(secs=>secs) end;
  c.presentation:=jsonb_set(jsonb_set(jsonb_set(c.presentation,'{presentationId}',to_jsonb(gen_random_uuid()::text)),
   '{startsAt}',to_jsonb(clock_timestamp())),'{expiresAt}',coalesce(to_jsonb(expiry),'null'::jsonb));
  c.presentation:=jsonb_set(c.presentation,'{payload,introSkipped}','false'::jsonb);
 elsif action='SKIP_INTRO' then
  if c.presentation is null or c.presentation->>'scene'<>'LINEUP' or
   c.presentation->>'presentationId' is distinct from p_command->>'presentationId' or
   (c.presentation->>'expiresAt')::timestamptz<=clock_timestamp() then raise exception 'INVALID_REQUEST'; end if;
  c.presentation:=jsonb_set(c.presentation,'{payload,introSkipped}','true'::jsonb);
 elsif action in ('HIDE','ISSUE_LINK','REVOKE_LINK','END') then c.presentation:=null;
 elsif action='REOPEN' then
  if c.status<>'ended' then raise exception 'INVALID_REQUEST'; end if;
  c.status:='active';
 end if;
 if action='ISSUE_LINK' then c.grant_id:=gen_random_uuid(); end if;
 if action in ('REVOKE_LINK','END') then c.grant_id:=null; end if;
 if action='END' then c.status:='ended'; end if;
 c.revision:=c.revision+1;
 update public.broadcast_v2_channels set status=c.status,revision=c.revision,grant_id=c.grant_id,
  context=c.context,presentation=c.presentation,published_source=c.published_source,
  published_roster=c.published_roster,published_score=c.published_score,published_result=c.published_result where id=c.id;
 if action in ('ISSUE_LINK','REVOKE_LINK','END') then
  delete from public.broadcast_v2_presence where channel_id=c.id; end if;
 result:=public.broadcast_v2_state(c.id,case when action='PUBLISH' and c.kind='tournament' then room end);
 insert into public.broadcast_v2_commands(command_id,channel_id,actor_id,request,action,context,revision)
 values(cmd_id,c.id,auth.uid(),p_command,action,c.context,c.revision);
 return result;
end $$;

create function public.read_broadcast_output_v2(p_grant uuid,p_known_revision bigint,p_ack jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare c public.broadcast_v2_channels; client uuid; rendered bigint; state text; now_at timestamptz:=clock_timestamp();
begin
 select * into c from public.broadcast_v2_channels where grant_id=p_grant;
 if not found then return '{"status":"revoked"}'::jsonb; end if;
 if c.status='ended' then return '{"status":"ended"}'::jsonb; end if;
 if jsonb_typeof(p_ack)='object' then
  begin
   client:=(p_ack->>'clientId')::uuid; rendered:=(p_ack->>'renderedRevision')::bigint;
   state:=p_ack->>'state';
   if client is not null and rendered=c.revision and state in ('rendered','hidden','suppressed','error') then
    select * into c from public.broadcast_v2_channels where id=c.id for update;
    if c.grant_id is distinct from p_grant then return '{"status":"revoked"}'::jsonb; end if;
    if rendered<>c.revision or exists(select from public.broadcast_v2_presence
     where channel_id=c.id and client_id=client and grant_id=p_grant and rendered_revision>rendered) then
     rendered:=null; end if;
    if rendered is not null then
    delete from public.broadcast_v2_presence where channel_id=c.id and last_seen_at<now_at-interval '60 seconds';
    insert into public.broadcast_v2_presence(channel_id,grant_id,client_id,rendered_revision,state)
    values(c.id,p_grant,client,rendered,state)
    on conflict(channel_id,client_id) do update set rendered_revision=excluded.rendered_revision,
     grant_id=excluded.grant_id,state=excluded.state,last_seen_at=now_at;
    delete from public.broadcast_v2_presence where (channel_id,client_id) in
     (select channel_id,client_id from public.broadcast_v2_presence where channel_id=c.id
      order by last_seen_at desc offset 8);
    end if;
   end if;
  exception when others then null;
  end;
 end if;
 if c.presentation is not null and (c.presentation->>'expiresAt')::timestamptz<=now_at then
  return jsonb_build_object('status','ok','schemaVersion',1,'revision',c.revision,'serverNow',now_at,'presentation',null);
 end if;
 if p_known_revision=c.revision then
  return jsonb_build_object('status','unchanged','schemaVersion',1,'revision',c.revision,'serverNow',now_at);
 end if;
 return jsonb_build_object('status','ok','schemaVersion',1,'revision',c.revision,'serverNow',now_at,'presentation',c.presentation);
end $$;

revoke all on function public.broadcast_v2_transfer_draft(),public.broadcast_v2_authorize(uuid),public.broadcast_v2_editing(uuid,uuid),
 public.broadcast_v2_result_at(uuid,jsonb),
 public.broadcast_v2_state(uuid,uuid),public.open_broadcast_v2(uuid,uuid),
 public.read_broadcast_control_v2(uuid,uuid),public.preview_broadcast_v2(uuid,jsonb),
 public.save_broadcast_draft_v2(uuid,jsonb),public.command_broadcast_v2(uuid,jsonb),
 public.read_broadcast_output_v2(uuid,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.open_broadcast_v2(uuid,uuid),public.read_broadcast_control_v2(uuid,uuid),
 public.preview_broadcast_v2(uuid,jsonb),public.save_broadcast_draft_v2(uuid,jsonb),
 public.command_broadcast_v2(uuid,jsonb) to authenticated;
grant execute on function public.read_broadcast_output_v2(uuid,bigint,jsonb) to anon,authenticated;
-- Migration 24 owns this function; databases without it have no platform guard to extend.
do $$ begin
 if to_regprocedure('public.install_platform_write_guards()') is not null then
  perform public.install_platform_write_guards();
 end if;
end $$;
notify pgrst,'reload schema';
commit;
