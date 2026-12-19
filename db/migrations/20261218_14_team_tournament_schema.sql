-- Team/Tournament v1.1. REVIEW ONLY: apply after verified 20261211_13.
begin;
do $$ begin
 if current_user <> 'postgres' or to_regprocedure('public.discover_rooms_v2()') is null
 then raise exception 'Reviewed postgres operator and migration 13 required'; end if;
end $$;

create table public.competition_teams (
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities,
 name text not null check(length(btrim(name)) between 1 and 80),
 logo text not null default '', captain_id uuid not null references auth.users,
 version bigint not null default 0, deleted_at timestamptz,
 created_at timestamptz not null default statement_timestamp(), unique(id,community_id)
);
create unique index competition_team_name on public.competition_teams(community_id,lower(btrim(name))) where deleted_at is null;
create table public.competition_team_members (
 team_id uuid not null, community_id uuid not null, account_id uuid not null references auth.users,
 joined_at timestamptz not null default statement_timestamp(),
 primary key(team_id,account_id), unique(community_id,account_id),
 foreign key(team_id,community_id) references public.competition_teams(id,community_id),
 foreign key(community_id,account_id) references public.community_members(community_id,user_id)
);
create table public.competition_team_requests (
 id uuid primary key,community_id uuid not null references public.communities,
 requester_id uuid not null references auth.users,name text not null check(length(btrim(name)) between 1 and 80),
 logo text not null default '',status text not null default 'pending' check(status in ('pending','approved','rejected')),
 team_id uuid references public.competition_teams,reviewer_id uuid references auth.users,
 reason text,created_at timestamptz not null default statement_timestamp(),decided_at timestamptz
);
create unique index competition_pending_request on public.competition_team_requests(community_id,requester_id) where status='pending';
create table public.competition_tournaments (
 id uuid primary key,community_id uuid not null references public.communities,
 btc_id uuid not null references auth.users,name text not null check(length(btrim(name)) between 1 and 120),
 description text not null default '',rules text not null default '',banner text not null default '',
 scope text not null check(scope in ('INTERNAL','PUBLIC','INVITATION')),
 format text not null check(format in ('SE','DE','GROUP_KNOCKOUT')),
 state text not null default 'DRAFT' check(state in ('DRAFT','REGISTRATION_OPEN','REGISTRATION_CLOSED','READY','IN_PROGRESS','COMPLETED')),
 starts_at timestamptz,ends_at timestamptz,registration_ends_at timestamptz,
 invite_hash text,version bigint not null default 0,graph_version integer not null default 0,
 points_per_win integer check(points_per_win between 1 and 1000000),
 graph jsonb,placements jsonb not null default '{}',locked_at timestamptz,
 champion_team_id uuid references public.competition_teams,
 created_at timestamptz not null default statement_timestamp(),completed_at timestamptz,
 check(ends_at is null or starts_at is null or ends_at>=starts_at),
 check(format='GROUP_KNOCKOUT' or points_per_win is null)
);
create index competition_tournament_community on public.competition_tournaments(community_id,state);
create table public.competition_registrations (
 id uuid primary key default gen_random_uuid(),tournament_id uuid not null references public.competition_tournaments,
 team_id uuid not null references public.competition_teams,
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 team_name text not null,team_logo text not null,submitted_by uuid not null references auth.users,
 reviewer_id uuid references auth.users,reason text,created_at timestamptz not null default statement_timestamp(),
 historical_roster jsonb,unique(tournament_id,team_id)
);
create index competition_registration_team on public.competition_registrations(team_id,tournament_id) where status='approved';
create table public.competition_matches (
 tournament_id uuid not null references public.competition_tournaments,node_id text not null,
 graph_version integer not null,team_a uuid references public.competition_teams,team_b uuid references public.competition_teams,
 best_of integer not null default 1 check(best_of in (1,3,5,7)),scheduled_at timestamptz,
 room_id uuid unique references public.rooms,series_id uuid unique references public.room_series,
 result_type text check(result_type in ('PLAYED','FORFEIT','BYE')),
 winner_id uuid references public.competition_teams,loser_id uuid references public.competition_teams,
 score_a integer not null default 0 check(score_a>=0),score_b integer not null default 0 check(score_b>=0),
 reason text,finalized_at timestamptz,actor_id uuid references auth.users,
 primary key(tournament_id,node_id),check(team_a is null or team_b is null or team_a<>team_b)
);
create table public.competition_achievements (
 tournament_id uuid not null references public.competition_tournaments,account_id uuid not null references auth.users,
 kind text not null default 'CHAMPION' check(kind='CHAMPION'),
 team_id uuid not null references public.competition_teams,tournament_name text not null,team_name text not null,
 earned_at timestamptz not null default statement_timestamp(),primary key(tournament_id,account_id,kind)
);
create table public.competition_receipts (
 actor_id uuid not null references auth.users,command_id uuid not null,
 payload jsonb not null,result jsonb not null,created_at timestamptz not null default statement_timestamp(),
 primary key(actor_id,command_id)
);
create table public.competition_lineups (
 room_id uuid not null references public.rooms,account_id uuid not null references auth.users,
 side text not null check(side in ('a','b')),slot integer not null check(slot between 1 and 5),
 primary key(room_id,account_id),unique(room_id,side,slot)
);
create table public.competition_tie_orders (
 tournament_id uuid not null references public.competition_tournaments,group_no integer not null,
 team_order uuid[] not null,actor_id uuid not null references auth.users,
 primary key(tournament_id,group_no)
);
alter table public.rooms add column competition_tournament_id uuid references public.competition_tournaments,
 add column competition_node_id text,
 add column competition_team_a_id uuid references public.competition_teams,
 add column competition_team_b_id uuid references public.competition_teams,
 add constraint competition_room_match foreign key(competition_tournament_id,competition_node_id)
 references public.competition_matches(tournament_id,node_id),
 add constraint competition_room_pair check((competition_tournament_id is null)=(competition_node_id is null));
create unique index competition_one_room on public.rooms(competition_tournament_id,competition_node_id)
 where competition_tournament_id is not null;

-- Invoker trigger: authenticated RPCs execute as postgres; direct service-role
-- DML cannot detach the discriminator and subsequently use Custom Room RPCs.
create function public.competition_room_direct_guard() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if current_user<>'postgres' and
  ((tg_op<>'INSERT' and old.competition_tournament_id is not null)
   or (tg_op<>'DELETE' and new.competition_tournament_id is not null))
 then raise exception 'TOURNAMENT_OPERATION_REQUIRED';end if;
 if tg_op='DELETE' then return old;end if;return new;
end $$;
revoke all on function public.competition_room_direct_guard() from public,anon,authenticated,service_role;
create trigger competition_room_direct_guard before insert or update or delete on public.rooms
 for each row execute function public.competition_room_direct_guard();

-- All module writers take this transaction lock before Community/Room row locks.
-- Conservative serialization for small/medium events avoids cross-community lock inversion.
create function public.competition_lock() returns void language sql volatile
set search_path=pg_catalog as $$select pg_advisory_xact_lock(18672701,1)$$;

create function public.competition_integrity() returns trigger language plpgsql security definer
set search_path=pg_catalog,public as $$
begin
 if exists(select from public.competition_teams t where t.deleted_at is null and
  (not exists(select from public.competition_team_members m where m.team_id=t.id and m.account_id=t.captain_id)
   or (select count(*) from public.competition_team_members m where m.team_id=t.id)>10))
 then raise exception 'TEAM_CAPTAIN_OR_CAPACITY'; end if;
 if exists(select from public.competition_team_members m join public.competition_teams t on t.id=m.team_id where t.deleted_at is not null)
 then raise exception 'DISSOLVED_TEAM_MEMBERS'; end if;
 if exists(select r.tournament_id,m.account_id from public.competition_registrations r
  join public.competition_tournaments t on t.id=r.tournament_id
  join public.competition_team_members m on m.team_id=r.team_id
  where r.status='approved' and t.state<>'COMPLETED'
  group by r.tournament_id,m.account_id having count(*)>1)
 then raise exception 'TOURNAMENT_ACCOUNT_DUPLICATE'; end if;
 return null;
end $$;
create constraint trigger competition_team_integrity after insert or update or delete on public.competition_teams
 deferrable initially deferred for each row execute function public.competition_integrity();
create constraint trigger competition_member_integrity after insert or update or delete on public.competition_team_members
 deferrable initially deferred for each row execute function public.competition_integrity();
create constraint trigger competition_registration_integrity after insert or update or delete on public.competition_registrations
 deferrable initially deferred for each row execute function public.competition_integrity();

create function public.competition_immutable() returns trigger language plpgsql set search_path=pg_catalog as $$
begin raise exception 'HISTORICAL_RECORD_IMMUTABLE'; end $$;
create trigger competition_award_immutable before update or delete on public.competition_achievements
 for each row execute function public.competition_immutable();
do $$ declare t text; p regprocedure; begin
 foreach t in array array['competition_teams','competition_team_members','competition_team_requests',
 'competition_tournaments','competition_registrations','competition_matches','competition_achievements',
 'competition_receipts','competition_lineups','competition_tie_orders'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 end loop;
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace and proname like 'competition_%' loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
 end loop;
end $$;
commit;
