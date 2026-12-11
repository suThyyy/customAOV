-- Community MVP (base-workspace docs/project/COMMUNITY_SCOPE.md, decisions 1–16; JSON shapes in
-- base-frontend-web/src/api/communityTypes.ts). Local review only. Applying to Supabase needs a
-- separate Owner approval, after 20261210_10. Must run as postgres.
-- Tables have RLS on and no client grants: every read and write goes through the SECURITY DEFINER
-- RPCs below. Errors are short codes in the exception message (see docs/COMMUNITY_CONTRACT.md).
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regclass('public.game_lobby_codes') is null then raise exception 'Apply 20261210_10 first'; end if;
end $$;

create table public.communities(
 id uuid primary key,
 name text not null check(length(name) between 1 and 80),
 description text not null default '' check(length(description)<=500),
 rules text not null default '' check(length(rules)<=2000),
 join_mode text not null check(join_mode in ('open','approval','invite')),
 moderated boolean not null default false,
 owner_id uuid not null references auth.users(id),
 version integer not null default 0 check(version>=0),
 created_at timestamptz not null default statement_timestamp(),
 deleted_at timestamptz
);
-- COM-BR-02: one owned (not deleted) Community per account.
create unique index communities_one_owned on public.communities(owner_id) where deleted_at is null;

create table public.community_members(
 community_id uuid not null references public.communities(id),
 user_id uuid not null references auth.users(id),
 role text not null check(role in ('owner','admin','member')),
 tier smallint check(tier between 1 and 5),
 joined_at timestamptz not null default statement_timestamp(),
 primary key(community_id,user_id)
);
create unique index community_one_owner on public.community_members(community_id) where role='owner';
create index community_members_user on public.community_members(user_id);

create table public.community_requests(
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id),
 user_id uuid not null references auth.users(id),
 status text not null default 'pending' check(status in ('pending','approved','rejected','cancelled')),
 seq bigint generated always as identity,
 created_at timestamptz not null default statement_timestamp(),
 decided_at timestamptz,
 decided_by uuid
);
create unique index community_one_pending_request on public.community_requests(community_id,user_id) where status='pending';

create table public.community_invites(
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id),
 user_id uuid not null references auth.users(id),
 invited_by uuid not null references auth.users(id),
 status text not null default 'pending' check(status in ('pending','accepted','declined','revoked')),
 created_at timestamptz not null default statement_timestamp(),
 decided_at timestamptz
);
create unique index community_one_pending_invite on public.community_invites(community_id,user_id) where status='pending';

create table public.community_posts(
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id),
 author_id uuid not null references auth.users(id),
 body text not null check(length(body) between 1 and 2000),
 announcement boolean not null default false,
 pinned boolean not null default false,
 status text not null check(status in ('pending','published','hidden')),
 created_at timestamptz not null default statement_timestamp(),
 deleted_at timestamptz
);
create index community_posts_feed on public.community_posts(community_id,created_at);
create table public.community_post_likes(
 post_id uuid not null references public.community_posts(id),
 user_id uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp(),
 primary key(post_id,user_id)
);
create table public.community_comments(
 id uuid primary key default gen_random_uuid(),
 post_id uuid not null references public.community_posts(id),
 author_id uuid not null references auth.users(id),
 body text not null check(length(body) between 1 and 500),
 created_at timestamptz not null default statement_timestamp(),
 deleted_at timestamptz
);
create table public.community_post_reports(
 post_id uuid not null references public.community_posts(id),
 user_id uuid not null references auth.users(id),
 reason text not null check(length(reason) between 1 and 200),
 created_at timestamptz not null default statement_timestamp(),
 dismissed_at timestamptz,
 primary key(post_id,user_id)
);

create table public.community_events(
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id),
 name text not null check(length(name) between 1 and 80),
 starts_at timestamptz not null,
 format text not null check(format in ('single','bo3','bo5','bo7')),
 host_id uuid not null references auth.users(id),
 note text not null default '' check(length(note)<=500),
 recurring boolean not null default false,
 cancelled_at timestamptz,
 room_id uuid unique references public.rooms(id),
 -- Recurring events: the copy created for next week points at the event it was made from.
 previous_event_id uuid unique references public.community_events(id),
 created_at timestamptz not null default statement_timestamp()
);
create index community_events_schedule on public.community_events(community_id,starts_at);
create table public.community_rsvps(
 event_id uuid not null references public.community_events(id),
 user_id uuid not null references auth.users(id),
 kind text not null check(kind in ('going','reserve')),
 -- Registration order; changing kind re-registers at the back.
 seq bigint generated always as identity,
 created_at timestamptz not null default statement_timestamp(),
 primary key(event_id,user_id)
);

create table public.community_command_receipts(
 community_id uuid not null references public.communities(id),
 command_id uuid not null,
 actor_id uuid not null,
 operation text not null,
 payload_hash text not null check(length(payload_hash)=64),
 result jsonb not null default '{}',
 created_at timestamptz not null default statement_timestamp(),
 primary key(community_id,command_id)
);

do $$ declare t text; begin
 foreach t in array array['communities','community_members','community_requests','community_invites','community_posts',
  'community_post_likes','community_comments','community_post_reports','community_events','community_rsvps','community_command_receipts'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 end loop;
end $$;
revoke all on sequence public.community_requests_seq_seq,public.community_rsvps_seq_seq from public,anon,authenticated,service_role;

-- Internal helpers (no client grants).
create function public.community_uid() returns uuid
language sql stable security definer set search_path=pg_catalog,public as $$
 select case when auth.uid() is not null and coalesce(auth.role(),'')='authenticated'
  and not public.huy9_is_anonymous_session() then auth.uid() end
$$;
create function public.community_require_uid() returns uuid
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_uid();
begin
 if me is null then raise exception 'not_authenticated' using errcode='42501'; end if;
 return me;
end $$;
create function public.community_role(p_community uuid,p_user uuid) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
 select role from public.community_members where community_id=p_community and user_id=p_user
$$;
create function public.community_need(p_role text,p_level text) returns void
language plpgsql set search_path=pg_catalog,public as $$
begin
 if p_role is null then raise exception 'not_member'; end if;
 if p_level='manager' and p_role not in ('owner','admin') then raise exception 'not_manager'; end if;
 if p_level='owner' and p_role<>'owner' then raise exception 'not_owner'; end if;
end $$;
-- Text field: must be a JSON string, trimmed length between p_min and p_max.
create function public.community_text(p jsonb,p_key text,p_min integer,p_max integer) returns text
language plpgsql immutable set search_path=pg_catalog,public as $$
declare v text;
begin
 if jsonb_typeof(p->p_key) is distinct from 'string' then raise exception 'invalid_input'; end if;
 v:=btrim(p->>p_key);
 if length(v) not between p_min and p_max then raise exception 'invalid_input'; end if;
 return v;
end $$;
create function public.community_bool(p jsonb,p_key text) returns boolean
language plpgsql immutable set search_path=pg_catalog,public as $$
begin
 if jsonb_typeof(p->p_key) is distinct from 'boolean' then raise exception 'invalid_input'; end if;
 return (p->>p_key)::boolean;
end $$;
create function public.community_id(p jsonb,p_key text) returns uuid
language plpgsql immutable set search_path=pg_catalog,public as $$
begin
 if jsonb_typeof(p->p_key) is distinct from 'string' then raise exception 'invalid_input'; end if;
 return (p->>p_key)::uuid;
exception when invalid_text_representation then raise exception 'invalid_input';
end $$;
create function public.community_settings(p jsonb) returns public.communities
language plpgsql immutable set search_path=pg_catalog,public as $$
declare c public.communities;
begin
 if p is null or jsonb_typeof(p)<>'object' then raise exception 'invalid_input'; end if;
 c.name:=public.community_text(p,'name',1,80);
 c.description:=public.community_text(p,'description',0,500);
 c.rules:=public.community_text(p,'rules',0,2000);
 c.join_mode:=public.community_text(p,'join_mode',1,20);
 if c.join_mode not in ('open','approval','invite') then raise exception 'invalid_input'; end if;
 c.moderated:=public.community_bool(p,'moderated');
 return c;
end $$;
create function public.community_event_input(p_community uuid,p jsonb) returns public.community_events
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare e public.community_events;
begin
 if p is null or jsonb_typeof(p)<>'object' then raise exception 'invalid_input'; end if;
 e.name:=public.community_text(p,'name',1,80);
 if jsonb_typeof(p->'starts_at') is distinct from 'string' then raise exception 'invalid_input'; end if;
 begin e.starts_at:=(p->>'starts_at')::timestamptz;
 exception when others then raise exception 'invalid_input'; end;
 if not isfinite(e.starts_at) then raise exception 'invalid_input'; end if;
 e.format:=public.community_text(p,'format',1,10);
 if e.format not in ('single','bo3','bo5','bo7') then raise exception 'invalid_input'; end if;
 e.host_id:=public.community_id(p,'host_id');
 e.note:=public.community_text(p,'note',0,500);
 e.recurring:=public.community_bool(p,'recurring');
 if public.community_role(p_community,e.host_id) is null then raise exception 'target_not_member'; end if;
 return e;
end $$;

-- CommunityPerson. There is no handle column in profiles: handle is the in-game name, falling back
-- to the display name. rank = game_profiles.current_rank, lane = first of game_profiles.main_roles.
create function public.community_person(p_user uuid) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_build_object('user_id',p_user,
  'display_name',coalesce(nullif(btrim(p.display_name),''),nullif(btrim(g.ingame_name),''),'Người chơi'),
  'handle',coalesce(nullif(btrim(g.ingame_name),''),nullif(btrim(p.display_name),''),left(p_user::text,8)),
  'rank',nullif(btrim(g.current_rank),''),
  'lane',nullif(btrim(g.main_roles[1]),''))
 from (select p_user) u left join public.profiles p on p.id=p_user left join public.game_profiles g on g.user_id=p_user
$$;

-- finished = its linked Room is closed; cancelled = cancelled by owner/admin; otherwise scheduled.
create function public.community_event_status(e public.community_events) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
 select case when e.cancelled_at is not null then 'cancelled'
  when exists(select from public.rooms where id=e.room_id and status='closed') then 'finished'
  else 'scheduled' end
$$;
create function public.community_event_json(e public.community_events,p_rsvp boolean) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_build_object('id',e.id,'name',e.name,'starts_at',e.starts_at,'format',e.format,'host_id',e.host_id,
  'note',e.note,'recurring',e.recurring,'status',public.community_event_status(e),'room_id',e.room_id,
  'going',case when p_rsvp then coalesce((select jsonb_agg(r.user_id order by r.seq) from public.community_rsvps r
   where r.event_id=e.id and r.kind='going'),'[]'::jsonb) else '[]'::jsonb end,
  'reserve',case when p_rsvp then coalesce((select jsonb_agg(r.user_id order by r.seq) from public.community_rsvps r
   where r.event_id=e.id and r.kind='reserve'),'[]'::jsonb) else '[]'::jsonb end)
$$;

create function public.community_summary(c public.communities,p_me uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare my_role text:=public.community_role(c.id,p_me);
begin
 return jsonb_build_object('id',c.id,'name',c.name,'description',c.description,'join_mode',c.join_mode,
  'owner_id',c.owner_id,'owner_name',public.community_person(c.owner_id)->>'display_name',
  'member_count',(select count(*) from public.community_members where community_id=c.id),
  -- Calendar month in Vietnam time.
  'events_this_month',(select count(*) from public.community_events e where e.community_id=c.id and e.cancelled_at is null
   and date_trunc('month',e.starts_at at time zone 'Asia/Ho_Chi_Minh')=date_trunc('month',statement_timestamp() at time zone 'Asia/Ho_Chi_Minh')),
  'open_room_id',case when my_role is not null then (select e.room_id from public.community_events e
   join public.rooms r on r.id=e.room_id where e.community_id=c.id and r.status='open' order by e.starts_at desc limit 1) end,
  'my_role',my_role,
  'my_request',case when p_me is not null and my_role is null then (select case when q.status in ('pending','rejected') then q.status end
   from public.community_requests q where q.community_id=c.id and q.user_id=p_me order by q.seq desc limit 1) end,
  'my_invite_id',case when p_me is not null and my_role is null then (select i.id from public.community_invites i
   where i.community_id=c.id and i.user_id=p_me and i.status='pending') end);
end $$;

create function public.community_add_member(p_community uuid,p_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if public.community_role(p_community,p_user) is not null then raise exception 'already_member'; end if;
 insert into public.community_members(community_id,user_id,role) values(p_community,p_user,'member');
 update public.community_requests set status='approved',decided_at=statement_timestamp()
  where community_id=p_community and user_id=p_user and status='pending';
 update public.community_invites set status='accepted',decided_at=statement_timestamp()
  where community_id=p_community and user_id=p_user and status='pending';
end $$;
-- Leaving or being kicked also drops RSVPs of events whose Room has not been opened yet.
create function public.community_remove_member(p_community uuid,p_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 delete from public.community_members where community_id=p_community and user_id=p_user;
 delete from public.community_rsvps r using public.community_events e
  where e.id=r.event_id and e.community_id=p_community and r.user_id=p_user and e.room_id is null and e.cancelled_at is null;
end $$;
create function public.community_finish(p_community uuid,p_command uuid,p_operation text,p_hash text,p_result jsonb default '{}') returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 update public.communities set version=version+1 where id=p_community;
 insert into public.community_command_receipts(community_id,command_id,actor_id,operation,payload_hash,result)
 values(p_community,p_command,auth.uid(),p_operation,p_hash,p_result);
end $$;

create function public.list_communities() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_uid();
begin
 return coalesce((select jsonb_agg(public.community_summary(c,me) order by c.created_at,c.id)
  from public.communities c where c.deleted_at is null),'[]'::jsonb);
end $$;

create function public.read_community(p_community_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_uid(); c public.communities; my_role text; mgr boolean; snap jsonb;
begin
 select * into c from public.communities where id=p_community_id;
 if not found or c.deleted_at is not null then raise exception 'not_found'; end if;
 my_role:=public.community_role(c.id,me);
 mgr:=coalesce(my_role in ('owner','admin'),false);
 snap:=public.community_summary(c,me)||jsonb_build_object('rules',c.rules,'moderated',c.moderated,'version',c.version);
 if my_role is null then
  -- Outsiders: summary, rules, owner and only the next upcoming scheduled event without RSVP lists.
  snap:=snap||jsonb_build_object('members','[]'::jsonb,'requests','[]'::jsonb,'invites','[]'::jsonb,'posts','[]'::jsonb,
   'sessions','[]'::jsonb,'events',coalesce((select jsonb_build_array(public.community_event_json(e,false))
    from public.community_events e where e.community_id=c.id and e.starts_at>=statement_timestamp()
    and public.community_event_status(e)='scheduled' order by e.starts_at,e.id limit 1),'[]'::jsonb));
 else
  snap:=snap||jsonb_build_object(
   'members',(select jsonb_agg(public.community_person(m.user_id)||jsonb_build_object('role',m.role,'tier',m.tier,'joined_at',m.joined_at)
    order by case m.role when 'owner' then 0 when 'admin' then 1 else 2 end,m.joined_at,m.user_id)
    from public.community_members m where m.community_id=c.id),
   'requests',case when mgr then coalesce((select jsonb_agg(public.community_person(q.user_id)||jsonb_build_object('id',q.id,'created_at',q.created_at) order by q.seq)
    from public.community_requests q where q.community_id=c.id and q.status='pending'),'[]'::jsonb) else '[]'::jsonb end,
   'invites',case when mgr then coalesce((select jsonb_agg(public.community_person(i.user_id)||jsonb_build_object('id',i.id,'invited_by',i.invited_by,'created_at',i.created_at)
    order by i.created_at,i.id) from public.community_invites i where i.community_id=c.id and i.status='pending'),'[]'::jsonb) else '[]'::jsonb end,
   'events',coalesce((select jsonb_agg(public.community_event_json(e,true) order by e.starts_at,e.id)
    from public.community_events e where e.community_id=c.id),'[]'::jsonb),
   'posts',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'author_id',p.author_id,'body',p.body,'announcement',p.announcement,
     'pinned',p.pinned,'status',p.status,'created_at',p.created_at,
     'like_count',(select count(*) from public.community_post_likes l where l.post_id=p.id),
     'liked_by_me',exists(select from public.community_post_likes l where l.post_id=p.id and l.user_id=me),
     'comments',coalesce((select jsonb_agg(jsonb_build_object('id',k.id,'author_id',k.author_id,'body',k.body,'created_at',k.created_at) order by k.created_at,k.id)
      from public.community_comments k where k.post_id=p.id and k.deleted_at is null),'[]'::jsonb),
     'reports',coalesce((select jsonb_agg(jsonb_build_object('user_id',r.user_id,'reason',r.reason) order by r.created_at,r.user_id)
      from public.community_post_reports r where r.post_id=p.id and r.dismissed_at is null and (mgr or r.user_id=me)),'[]'::jsonb))
    order by p.pinned desc,p.created_at desc,p.id)
    from public.community_posts p where p.community_id=c.id and p.deleted_at is null
     and (p.status='published' or mgr or (p.status='pending' and p.author_id=me))),'[]'::jsonb),
   -- Sessions: non-cancelled events with a Room that is closed or has confirmed Games. Games are confirmed
   -- (ended, winner set), not cancelled, numbered 1..n across the Room; only account members' user ids.
   'sessions',coalesce((select jsonb_agg(jsonb_build_object('event_id',x.id,'room_id',x.room_id,'name',x.name,'played_at',x.played_at,
     'format',x.format,'games',x.games) order by x.played_at desc,x.id) from (
    select e.id,e.room_id,e.name,e.format,coalesce(gs.first_start,e.starts_at) played_at,coalesce(gs.games,'[]'::jsonb) games
    from public.community_events e join public.rooms rm on rm.id=e.room_id
    left join lateral (select min(g.started_at) first_start,jsonb_agg(jsonb_build_object('game_no',g.n,
      'winner',case g.winner when 'a' then 'blue' else 'red' end,
      'blue',coalesce((select jsonb_agg(m.user_id order by gp.slot) from public.game_players gp join public.room_members m on m.id=gp.member_id
        where gp.game_id=g.id and gp.team='a' and m.member_kind='account' and m.user_id is not null),'[]'::jsonb),
      'red',coalesce((select jsonb_agg(m.user_id order by gp.slot) from public.game_players gp join public.room_members m on m.id=gp.member_id
        where gp.game_id=g.id and gp.team='b' and m.member_kind='account' and m.user_id is not null),'[]'::jsonb)) order by g.n) games
     from (select sg.*,row_number() over(order by s.round_no,sg.game_no) n from public.series_games sg
      join public.room_series s on s.id=sg.series_id where s.room_id=e.room_id and sg.ended_at is not null
      and sg.cancelled_at is null and sg.winner is not null) g) gs on true
    where e.community_id=c.id and e.cancelled_at is null and (rm.status='closed' or gs.games is not null)) x),'[]'::jsonb));
 end if;
 return snap||jsonb_build_object('people',coalesce((select jsonb_agg(public.community_person(u) order by public.community_person(u)->>'display_name',u)
  from (select distinct (x#>>'{}')::uuid u from unnest(array['$.owner_id','$.members[*].user_id','$.requests[*].user_id','$.invites[*].user_id',
   '$.invites[*].invited_by','$.events[*].host_id','$.events[*].going[*]','$.events[*].reserve[*]','$.posts[*].author_id',
   '$.posts[*].comments[*].author_id','$.posts[*].reports[*].user_id','$.sessions[*].games[*].blue[*]','$.sessions[*].games[*].red[*]']) p(path),
   jsonb_path_query(snap,p.path::jsonpath) x where jsonb_typeof(x)='string') ids),'[]'::jsonb));
end $$;

create function public.create_community(p_command_id uuid,p_settings jsonb) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.community_require_uid(); s public.communities; hash text; old public.community_command_receipts;
begin
 -- Creating needs an approved platform organizer/admin; SHARE serializes with role revocation.
 perform 1 from public.profiles where id=me and role in ('organizer','admin') and role_approved_at is not null for share;
 if not found then raise exception 'not_organizer' using errcode='42501'; end if;
 if p_command_id is null then raise exception 'invalid_input'; end if;
 hash:=encode(extensions.digest(jsonb_build_object('settings',p_settings)::text,'sha256'),'hex');
 perform pg_advisory_xact_lock(hashtextextended('community-create:'||p_command_id::text,0));
 if exists(select from public.communities where id=p_command_id) then
  select * into old from public.community_command_receipts where community_id=p_command_id and command_id=p_command_id;
  if not found or old.actor_id<>me or old.operation<>'create_community' or old.payload_hash<>hash then raise exception 'command_mismatch'; end if;
  return p_command_id;
 end if;
 s:=public.community_settings(p_settings);
 perform pg_advisory_xact_lock(hashtextextended('community-owner:'||me::text,0));
 if exists(select from public.communities where owner_id=me and deleted_at is null) then raise exception 'already_owner'; end if;
 insert into public.communities(id,name,description,rules,join_mode,moderated,owner_id)
 values(p_command_id,s.name,s.description,s.rules,s.join_mode,s.moderated,me);
 insert into public.community_members(community_id,user_id,role) values(p_command_id,me,'owner');
 perform public.community_finish(p_command_id,p_command_id,'create_community',hash,jsonb_build_object('community_id',p_command_id));
 return p_command_id;
end $$;

create function public.command_community(p_community_id uuid,p_expected_version integer,p_command_id uuid,p_action jsonb) returns void
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.community_require_uid(); c public.communities; t text; hash text; old public.community_command_receipts;
 my_role text; target uuid; target_role text; v_id uuid; v_text text; v_bool boolean; v_tier integer;
 s public.communities; ev public.community_events; inp public.community_events; post public.community_posts;
 req public.community_requests; inv public.community_invites;
begin
 if p_command_id is null or p_action is null or jsonb_typeof(p_action)<>'object'
  or jsonb_typeof(p_action->'type') is distinct from 'string' then raise exception 'invalid_input'; end if;
 t:=p_action->>'type';
 hash:=encode(extensions.digest(jsonb_build_object('version',p_expected_version,'action',p_action)::text,'sha256'),'hex');
 select * into c from public.communities where id=p_community_id for update;
 if not found then raise exception 'not_found'; end if;
 -- Replay before the version check: a retried command carries the version it was sent with.
 select * into old from public.community_command_receipts where community_id=c.id and command_id=p_command_id;
 if found then
  if old.actor_id<>me or old.operation<>t or old.payload_hash<>hash then raise exception 'command_mismatch'; end if;
  return;
 end if;
 if c.deleted_at is not null then raise exception 'not_found'; end if;
 if p_expected_version is distinct from c.version then raise exception 'stale_version' using errcode='40001'; end if;
 my_role:=public.community_role(c.id,me);

 if t='update_settings' then
  perform public.community_need(my_role,'manager');
  s:=public.community_settings(p_action->'settings');
  update public.communities set name=s.name,description=s.description,rules=s.rules,join_mode=s.join_mode,moderated=s.moderated where id=c.id;
 elsif t='delete_community' then
  perform public.community_need(my_role,'owner');
  if jsonb_typeof(p_action->'confirm_name') is distinct from 'string' or btrim(p_action->>'confirm_name')<>c.name then raise exception 'invalid_input'; end if;
  update public.communities set deleted_at=statement_timestamp() where id=c.id;
 elsif t='join' then
  if my_role is not null then raise exception 'already_member'; end if;
  if c.join_mode<>'open' then raise exception 'join_mode'; end if;
  perform public.community_add_member(c.id,me);
 elsif t='request' then
  if my_role is not null then raise exception 'already_member'; end if;
  if c.join_mode<>'approval' then raise exception 'join_mode'; end if;
  if exists(select from public.community_requests where community_id=c.id and user_id=me and status='pending') then raise exception 'already_requested'; end if;
  insert into public.community_requests(community_id,user_id) values(c.id,me);
 elsif t='cancel_request' then
  update public.community_requests set status='cancelled',decided_at=statement_timestamp()
   where community_id=c.id and user_id=me and status='pending';
  if not found then raise exception 'not_found'; end if;
 elsif t='leave' then
  perform public.community_need(my_role,'member');
  if my_role='owner' then raise exception 'owner_must_transfer'; end if;
  perform public.community_remove_member(c.id,me);
 elsif t='decide_request' then
  perform public.community_need(my_role,'manager');
  v_id:=public.community_id(p_action,'request_id'); v_bool:=public.community_bool(p_action,'approve');
  select * into req from public.community_requests where id=v_id and community_id=c.id and status='pending' for update;
  if not found then raise exception 'not_found'; end if;
  if v_bool then
   perform public.community_add_member(c.id,req.user_id);
  else
   update public.community_requests set status='rejected',decided_at=statement_timestamp(),decided_by=me where id=req.id;
  end if;
  update public.community_requests set decided_by=me where id=req.id;
 elsif t='invite' then
  perform public.community_need(my_role,'manager');
  target:=public.community_id(p_action,'user_id');
  if not exists(select from auth.users where id=target and not coalesce(is_anonymous,false)) then raise exception 'not_found'; end if;
  if public.community_role(c.id,target) is not null then raise exception 'already_member'; end if;
  if exists(select from public.community_invites where community_id=c.id and user_id=target and status='pending') then raise exception 'already_invited'; end if;
  insert into public.community_invites(community_id,user_id,invited_by) values(c.id,target,me);
 elsif t='revoke_invite' then
  perform public.community_need(my_role,'manager');
  update public.community_invites set status='revoked',decided_at=statement_timestamp()
   where id=public.community_id(p_action,'invite_id') and community_id=c.id and status='pending';
  if not found then raise exception 'not_found'; end if;
 elsif t='respond_invite' then
  v_id:=public.community_id(p_action,'invite_id'); v_bool:=public.community_bool(p_action,'accept');
  select * into inv from public.community_invites where id=v_id and community_id=c.id and user_id=me and status='pending' for update;
  if not found then raise exception 'not_found'; end if;
  -- An invite admits the account in every join mode, including approval.
  if v_bool then perform public.community_add_member(c.id,me);
  else update public.community_invites set status='declined',decided_at=statement_timestamp() where id=inv.id; end if;
 elsif t in ('set_role','transfer_owner','set_tier','kick') then
  perform public.community_need(my_role,case when t in ('set_role','transfer_owner') then 'owner' else 'manager' end);
  target:=public.community_id(p_action,'user_id');
  target_role:=public.community_role(c.id,target);
  if target_role is null then raise exception 'target_not_member'; end if;
  if t='set_role' then
   v_text:=public.community_text(p_action,'role',1,10);
   if v_text not in ('admin','member') then raise exception 'invalid_input'; end if;
   if target_role='owner' then raise exception 'cannot_target_owner'; end if;
   update public.community_members set role=v_text where community_id=c.id and user_id=target;
  elsif t='transfer_owner' then
   if target=me then raise exception 'invalid_input'; end if;
   perform pg_advisory_xact_lock(hashtextextended('community-owner:'||target::text,0));
   if exists(select from public.communities where owner_id=target and deleted_at is null) then raise exception 'already_owner'; end if;
   update public.community_members set role='admin' where community_id=c.id and user_id=me;
   update public.community_members set role='owner' where community_id=c.id and user_id=target;
   update public.communities set owner_id=target where id=c.id;
  elsif t='set_tier' then
   if jsonb_typeof(p_action->'tier') is null or jsonb_typeof(p_action->'tier')='null' then v_tier:=null;
   elsif jsonb_typeof(p_action->'tier')='number' and (p_action->>'tier') ~ '^[1-5]$' then v_tier:=(p_action->>'tier')::integer;
   else raise exception 'invalid_input'; end if;
   update public.community_members set tier=v_tier where community_id=c.id and user_id=target;
  else
   if target=me then raise exception 'invalid_input'; end if;
   if target_role='owner' then raise exception 'cannot_target_owner'; end if;
   -- Admins kick plain members only.
   if my_role='admin' and target_role<>'member' then raise exception 'not_owner'; end if;
   perform public.community_remove_member(c.id,target);
  end if;
 elsif t='create_post' then
  perform public.community_need(my_role,'member');
  v_text:=public.community_text(p_action,'body',1,2000); v_bool:=public.community_bool(p_action,'announcement');
  if v_bool and my_role not in ('owner','admin') then raise exception 'not_manager'; end if;
  insert into public.community_posts(community_id,author_id,body,announcement,pinned,status)
  values(c.id,me,v_text,v_bool,v_bool,case when c.moderated and my_role='member' then 'pending' else 'published' end);
 elsif t in ('moderate_post','report_post','like_post','comment','delete_comment') then
  perform public.community_need(my_role,case when t='moderate_post' then 'manager' else 'member' end);
  select * into post from public.community_posts where id=public.community_id(p_action,'post_id') and community_id=c.id and deleted_at is null for update;
  if not found then raise exception 'not_found'; end if;
  if t='moderate_post' then
   v_text:=public.community_text(p_action,'op',1,20);
   if v_text='approve' and post.status='pending' then update public.community_posts set status='published' where id=post.id;
   elsif v_text='reject' and post.status='pending' then update public.community_posts set deleted_at=statement_timestamp() where id=post.id;
   elsif v_text in ('pin','unpin') then update public.community_posts set pinned=(v_text='pin') where id=post.id;
   elsif v_text='hide' and post.status='published' then update public.community_posts set status='hidden' where id=post.id;
   elsif v_text='unhide' and post.status='hidden' then update public.community_posts set status='published' where id=post.id;
   elsif v_text='delete' then update public.community_posts set deleted_at=statement_timestamp() where id=post.id;
   elsif v_text='dismiss_reports' then update public.community_post_reports set dismissed_at=statement_timestamp() where post_id=post.id and dismissed_at is null;
   elsif v_text in ('approve','reject','hide','unhide') then raise exception 'invalid_state';
   else raise exception 'invalid_input'; end if;
  elsif t='delete_comment' then
   update public.community_comments set deleted_at=statement_timestamp()
    where id=public.community_id(p_action,'comment_id') and post_id=post.id and deleted_at is null
    and (author_id=me or my_role in ('owner','admin'))
   returning id into v_id;
   if v_id is null then
    if exists(select from public.community_comments where id=public.community_id(p_action,'comment_id') and post_id=post.id and deleted_at is null)
    then raise exception 'not_manager'; end if;
    raise exception 'not_found';
   end if;
  else
   -- Members interact with published posts only.
   if post.status<>'published' then raise exception 'not_found'; end if;
   if t='report_post' then
    v_text:=public.community_text(p_action,'reason',1,200);
    insert into public.community_post_reports(post_id,user_id,reason) values(post.id,me,v_text)
    on conflict(post_id,user_id) do update set reason=excluded.reason,created_at=statement_timestamp(),dismissed_at=null;
   elsif t='like_post' then
    if public.community_bool(p_action,'like') then
     insert into public.community_post_likes(post_id,user_id) values(post.id,me) on conflict do nothing;
    else delete from public.community_post_likes where post_id=post.id and user_id=me; end if;
   else
    insert into public.community_comments(post_id,author_id,body) values(post.id,me,public.community_text(p_action,'body',1,500));
   end if;
  end if;
 elsif t='create_event' then
  perform public.community_need(my_role,'manager');
  inp:=public.community_event_input(c.id,p_action->'event');
  insert into public.community_events(community_id,name,starts_at,format,host_id,note,recurring)
  values(c.id,inp.name,inp.starts_at,inp.format,inp.host_id,inp.note,inp.recurring);
 elsif t in ('update_event','cancel_event','rsvp') then
  perform public.community_need(my_role,case when t='rsvp' then 'member' else 'manager' end);
  select * into ev from public.community_events where id=public.community_id(p_action,'event_id') and community_id=c.id for update;
  if not found then raise exception 'not_found'; end if;
  -- Once the Room is opened (or the event is cancelled) the event and its RSVP list are frozen.
  if ev.cancelled_at is not null or ev.room_id is not null then raise exception 'event_closed'; end if;
  if t='update_event' then
   inp:=public.community_event_input(c.id,p_action->'event');
   update public.community_events set name=inp.name,starts_at=inp.starts_at,format=inp.format,host_id=inp.host_id,
    note=inp.note,recurring=inp.recurring where id=ev.id;
  elsif t='cancel_event' then
   update public.community_events set cancelled_at=statement_timestamp() where id=ev.id;
  else
   v_text:=public.community_text(p_action,'kind',1,10);
   if v_text not in ('going','reserve','none') then raise exception 'invalid_input'; end if;
   if v_text='none' then delete from public.community_rsvps where event_id=ev.id and user_id=me;
   elsif not exists(select from public.community_rsvps where event_id=ev.id and user_id=me and kind=v_text) then
    delete from public.community_rsvps where event_id=ev.id and user_id=me;
    insert into public.community_rsvps(event_id,user_id,kind) values(ev.id,me,v_text);
   end if;
  end if;
 else
  raise exception 'invalid_input';
 end if;
 perform public.community_finish(c.id,p_command_id,t,hash);
end $$;

create function public.search_invitable_users(p_community_id uuid,p_query text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_require_uid(); q text:=lower(btrim(coalesce(p_query,'')));
begin
 if not exists(select from public.communities where id=p_community_id and deleted_at is null) then raise exception 'not_found'; end if;
 perform public.community_need(public.community_role(p_community_id,me),'manager');
 if length(q) not between 1 and 80 then raise exception 'invalid_input'; end if;
 return coalesce((select jsonb_agg(public.community_person(x.id) order by x.name,x.id) from (
  select u.id,coalesce(nullif(btrim(p.display_name),''),g.ingame_name,'') name from auth.users u
  left join public.profiles p on p.id=u.id left join public.game_profiles g on g.user_id=u.id
  where not coalesce(u.is_anonymous,false)
   and not exists(select from public.community_members m where m.community_id=p_community_id and m.user_id=u.id)
   and (position(q in lower(coalesce(p.display_name,'')))>0 or position(q in lower(coalesce(g.ingame_name,'')))>0)
  order by 2,1 limit 10) x),'[]'::jsonb);
end $$;

do $$ declare sig text; begin
 foreach sig in array array['community_uid()','community_require_uid()','community_role(uuid,uuid)','community_need(text,text)',
  'community_text(jsonb,text,integer,integer)','community_bool(jsonb,text)','community_id(jsonb,text)','community_settings(jsonb)',
  'community_event_input(uuid,jsonb)','community_person(uuid)','community_event_status(public.community_events)',
  'community_event_json(public.community_events,boolean)','community_summary(public.communities,uuid)',
  'community_add_member(uuid,uuid)','community_remove_member(uuid,uuid)','community_finish(uuid,uuid,text,text,jsonb)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
 end loop;
 foreach sig in array array['list_communities()','read_community(uuid)','create_community(uuid,jsonb)',
  'command_community(uuid,integer,uuid,jsonb)','search_invitable_users(uuid,text)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
  execute 'grant execute on function public.'||sig||' to authenticated';
 end loop;
 execute 'grant execute on function public.list_communities() to anon';
 execute 'grant execute on function public.read_community(uuid) to anon';
end $$;
commit;
