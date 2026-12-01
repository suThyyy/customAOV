-- HUY-31 LOCAL REVIEW ONLY. No v2 lifecycle activation or Hero/Lane changes.
-- Requires the Phase 3 schema and approved-role helper from migration 20261123_02.
begin;

do $$ begin
 if current_user <> 'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.require_room_organizer(uuid)') is null then
  raise exception 'Role foundation missing; stop and review';
 end if;
end $$;

-- Live audit: historical Supabase default grants expose these identity sequences
-- to anon/authenticated, including setval. RPCs run as postgres and need no
-- client sequence privileges. Preserve service-role access pending its own policy.
revoke all on sequence public.room_queue_entries_queue_seq_seq,
 public.game_result_revisions_id_seq from public,anon,authenticated;

-- Serialize legacy START and backfill: no Game can slip between inventory and capture.
lock table public.rooms, public.room_series, public.series_games, public.series_players
 in access exclusive mode;

alter table public.rooms
 add column room_mode text check(room_mode in ('NORMAL','COMPETITIVE')),
 add column lifecycle_contract_version smallint not null default 1
  check(lifecycle_contract_version in (1,2));
update public.rooms set room_mode='COMPETITIVE' where best_of is not null;
-- Legacy NULL configuration is deliberately NOT classified as NORMAL.
alter table public.rooms drop constraint rooms_best_of_check;
alter table public.rooms add constraint rooms_best_of_check check(best_of in (1,3,5,7));
alter table public.room_series drop constraint room_series_best_of_check;
alter table public.room_series add constraint room_series_best_of_check check(best_of in (1,3,5,7));
alter table public.room_series add column rules_version smallint not null default 1
 check(rules_version in (1,2));

create function public.guard_room_modes_foundation() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 -- Schema expansion is not permission to use an unfinished lifecycle via old RPCs.
 if new.lifecycle_contract_version<>1 or new.room_mode='NORMAL' or new.best_of=1 then
  raise exception 'ROOM_MODES_V2_NOT_READY' using errcode='55000';
 end if;
 if new.best_of is not null then new.room_mode:='COMPETITIVE';
 elsif new.room_mode is not null then
  raise exception 'Legacy unconfigured Room must remain unclassified';
 end if;
 return new;
end $$;
create trigger room_modes_foundation before insert or update on public.rooms
 for each row execute function public.guard_room_modes_foundation();

create function public.guard_series_rules_foundation() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if new.rules_version<>1 or new.best_of=1 then
  raise exception 'ROOM_MODES_V2_NOT_READY' using errcode='55000';
 end if;
 return new;
end $$;
create trigger series_rules_foundation before insert or update on public.room_series
 for each row execute function public.guard_series_rules_foundation();

-- Header seals the entire set, including INSERTs into an already captured Game.
create table public.game_roster_snapshots(
 game_id uuid primary key references public.series_games(id),
 room_id uuid not null references public.rooms(id),
 snapshot_origin text not null check(snapshot_origin in ('legacy_series_backfill','legacy_start_capture')),
 source_version smallint not null default 1 check(source_version=1),
 captured_at timestamptz not null default statement_timestamp(),
 sealed boolean not null default false
);
create table public.game_players(
 game_id uuid not null references public.game_roster_snapshots(game_id),
 -- Historical identity, intentionally no live membership FK/cascade.
 member_id uuid not null,
 display_name text not null,
 slot smallint not null check(slot between 1 and 10),
 team text not null check(team in ('a','b')),
 skill_mode text, skill_value text, skill_score numeric,
 primary key(game_id,member_id), unique(game_id,slot)
);

create function public.guard_game_roster_header() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if tg_op='DELETE' or (tg_op='UPDATE' and old.sealed) then
  raise exception 'GAME_ROSTER_IMMUTABLE' using errcode='55000';
 end if;
 if tg_op='UPDATE' and (new.game_id<>old.game_id or new.room_id<>old.room_id
   or new.snapshot_origin<>old.snapshot_origin or new.source_version<>old.source_version
   or new.captured_at<>old.captured_at) then
  raise exception 'Snapshot identity is immutable';
 end if;
 if not exists(select from public.series_games g join public.room_series s on s.id=g.series_id
   where g.id=new.game_id and s.room_id=new.room_id) then
  raise exception 'Game/Room mismatch';
 end if;
 if new.sealed and ((select count(*) from public.game_players where game_id=new.game_id)<>10
  or (select count(*) from public.game_players where game_id=new.game_id and team='a')<>5
  or (select count(*) from public.game_players where game_id=new.game_id and team='b')<>5) then
  raise exception 'Cannot seal incomplete 5v5 Game roster';
 end if;
 return new;
end $$;
create trigger immutable_game_roster_header before insert or update or delete
 on public.game_roster_snapshots for each row execute function public.guard_game_roster_header();

create function public.guard_game_player_snapshot() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
declare target uuid;
begin
 target:=case when tg_op='INSERT' then new.game_id else old.game_id end;
 -- Lock the header too: an insert cannot race sealing a snapshot.
 perform 1 from public.game_roster_snapshots where game_id=target and not sealed for update;
 if not found or tg_op<>'INSERT' then
  raise exception 'GAME_ROSTER_IMMUTABLE' using errcode='55000';
 end if;
 return new;
end $$;
create trigger immutable_game_players before insert or update or delete on public.game_players
 for each row execute function public.guard_game_player_snapshot();

create function public.capture_legacy_game_roster(p_game_id uuid,p_origin text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare g public.series_games; s public.room_series;
begin
 select * into strict g from public.series_games where id=p_game_id for update;
 select * into strict s from public.room_series where id=g.series_id;
 if exists(select from public.game_roster_snapshots where game_id=g.id and sealed) then
  return; -- Idempotent backfill never re-reads mutable membership or overwrites a snapshot.
 end if;
 if s.rules_version<>1 then raise exception 'Legacy capture cannot snapshot v2'; end if;
 if (select count(*) from public.series_players where series_id=s.id)<>10
  or (select count(*) from public.series_players where series_id=s.id and team='a')<>5
  or (select count(*) from public.series_players where series_id=s.id and team='b')<>5 then
  raise exception 'Malformed legacy Series roster: %',s.id;
 end if;
 insert into public.game_roster_snapshots(game_id,room_id,snapshot_origin)
 values(g.id,s.room_id,p_origin);
 insert into public.game_players(game_id,member_id,display_name,slot,team)
 select g.id,member_id,display_name,slot,team from public.series_players where series_id=s.id;
 -- Historical skill metadata was not captured in series_players: retain unknown NULL.
 update public.game_roster_snapshots set sealed=true where game_id=g.id;
end $$;

do $$ declare g record; begin
 for g in select id from public.series_games order by id loop
  perform public.capture_legacy_game_roster(g.id,'legacy_series_backfill');
 end loop;
end $$;

create function public.capture_started_legacy_game() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.capture_legacy_game_roster(new.id,'legacy_start_capture');
 return new;
end $$;
create trigger capture_started_game after insert on public.series_games
 for each row execute function public.capture_started_legacy_game();

-- Foundation-only tables, not yet writable via a client RPC.
create table public.room_game_preparations(
 id uuid primary key default gen_random_uuid(), room_id uuid not null references public.rooms(id),
 series_id uuid references public.room_series(id),
 completed_game_id uuid references public.series_games(id),
 planned_game_no integer not null check(planned_game_no between 1 and 7),
 revision bigint not null default 0 check(revision>=0),
 state text not null default 'draft' check(state in ('draft','consumed','discarded')),
 rotation text check(rotation in ('keep','refresh'))
);
create unique index room_one_draft_preparation on public.room_game_preparations(room_id) where state='draft';
create function public.guard_preparation_room_links() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if new.series_id is not null and not exists(select from public.room_series where id=new.series_id and room_id=new.room_id)
 or new.completed_game_id is not null and not exists(select from public.series_games g
  join public.room_series s on s.id=g.series_id where g.id=new.completed_game_id and s.room_id=new.room_id) then
  raise exception 'Preparation references a different Room';
 end if;
 return new;
end $$;
create trigger preparation_room_links before insert or update on public.room_game_preparations
 for each row execute function public.guard_preparation_room_links();
create table public.room_command_receipts(
 room_id uuid not null references public.rooms(id), command_id uuid not null,
 actor_id uuid not null, operation text not null check(length(btrim(operation))>0),
 payload_hash text not null check(length(payload_hash)=64), result_reference jsonb not null,
 created_at timestamptz not null default statement_timestamp(), primary key(room_id,command_id)
);
create unique index series_one_started_unconfirmed_game on public.series_games(series_id) where ended_at is null;

alter table public.game_roster_snapshots enable row level security;
alter table public.game_players enable row level security;
alter table public.room_game_preparations enable row level security;
alter table public.room_command_receipts enable row level security;
revoke all on public.game_roster_snapshots,public.game_players,public.room_game_preparations,public.room_command_receipts
 from public,anon,authenticated,service_role;
grant select on public.game_roster_snapshots,public.game_players to authenticated;
-- Existing anonymous-session helper is private on some reviewed deployments.
-- Policies must not widen its ACL just to evaluate a new read policy.
create function public.can_read_game_roster(p_room_id uuid) returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select auth.uid() is not null and coalesce(auth.role(),'')='authenticated'
  and not public.huy9_is_anonymous_session() and public.huy9_can_access_room(p_room_id)
$$;
create policy member_read on public.game_roster_snapshots for select to authenticated using (
 public.can_read_game_roster(room_id));
create policy member_read on public.game_players for select to authenticated using (
 exists(select from public.game_roster_snapshots h where h.game_id=game_players.game_id));

create function public.read_room_capabilities(p_room_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 if p_room_id is not null then
  select * into r from public.rooms where id=p_room_id and public.huy9_can_access_room(id);
  if not found then raise exception 'Room access denied' using errcode='42501'; end if;
 end if;
 return jsonb_build_object('schema_version',2,'lifecycle_contract_version',1,
  'room_mode',r.room_mode,'game_roster_snapshots',true,'v2_mutations_enabled',false,
  'create_best_of',jsonb_build_array(3,5,7),'planned_best_of',jsonb_build_array(1,3,5,7),
  'normal_enabled',false,'between_game_preparation',false,'immutable_results_enabled',false,
  'hero_lane_timing','post_start_until_result_confirmation','hero_lane_integration_ready',false);
end $$;
create function public.read_game_roster(p_game_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare h public.game_roster_snapshots;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 select * into h from public.game_roster_snapshots where game_id=p_game_id and sealed
  and public.huy9_can_access_room(room_id);
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 return jsonb_build_object('game_id',h.game_id,'room_id',h.room_id,'snapshot_origin',h.snapshot_origin,
  'source_version',h.source_version,'captured_at',h.captured_at,
  'players',(select jsonb_agg(to_jsonb(p) order by slot) from public.game_players p where game_id=h.game_id));
end $$;

revoke all on function public.guard_room_modes_foundation(),public.guard_series_rules_foundation(),
 public.guard_game_roster_header(),public.guard_game_player_snapshot(),
 public.capture_legacy_game_roster(uuid,text),public.capture_started_legacy_game(),
 public.guard_preparation_room_links(),public.can_read_game_roster(uuid),public.read_room_capabilities(uuid),public.read_game_roster(uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.can_read_game_roster(uuid),public.read_room_capabilities(uuid),public.read_game_roster(uuid) to authenticated;
notify pgrst, 'reload schema';
commit;
