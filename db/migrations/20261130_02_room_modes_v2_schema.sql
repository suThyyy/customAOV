-- HUY-31/36: expand only; all v2 operations remain gated until migration 08.
begin;
create table public.room_modes_release(
 singleton boolean primary key default true check(singleton),
 create_enabled boolean not null default false,
 operate_enabled boolean not null default false,
 results_locked boolean not null default false
);
insert into public.room_modes_release default values;
alter table public.room_modes_release enable row level security;
revoke all on public.room_modes_release from public,anon,authenticated,service_role;
alter table public.rooms add column phase_v2 text check(phase_v2 in
 ('OPEN','PREPARING','IN_GAME','BETWEEN_GAMES','MATCH_COMPLETE','SERIES_COMPLETE','CLOSED'));
alter table public.room_current_players add column preparation_id uuid references public.room_game_preparations(id);
alter table public.series_games add column confirmed_at timestamptz,
 add column confirmed_by uuid;
alter table public.game_roster_snapshots drop constraint game_roster_snapshots_snapshot_origin_check;
alter table public.game_roster_snapshots add constraint game_roster_snapshots_snapshot_origin_check
 check(snapshot_origin in ('legacy_series_backfill','legacy_start_capture','game_start_v2'));
alter table public.game_roster_snapshots drop constraint game_roster_snapshots_source_version_check;
alter table public.game_roster_snapshots add constraint game_roster_snapshots_source_version_check check(source_version in (1,2));

create or replace function public.guard_room_modes_foundation() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if new.lifecycle_contract_version=2 then
  if not coalesce((select operate_enabled from public.room_modes_release),false) then
   raise exception 'ROOM_MODES_V2_NOT_READY' using errcode='55000';
  end if;
  if new.room_mode is null or new.room_name is null or new.play_style is null or new.allocation_mode is null
   or new.phase_v2 is null or (new.room_mode='NORMAL' and new.best_of is not null)
   or (new.room_mode='COMPETITIVE' and (new.best_of is null or new.best_of not in (1,3,5,7))) then
   raise exception 'Invalid v2 Room configuration';
  end if;
 else
  if new.best_of=1 or new.room_mode='NORMAL' then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
  if new.best_of is not null then new.room_mode:='COMPETITIVE';
  elsif new.room_mode is not null then raise exception 'Legacy Room must remain unclassified'; end if;
 end if;
 return new;
end $$;
create or replace function public.guard_series_rules_foundation() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 if new.rules_version=2 then
  if not coalesce((select operate_enabled from public.room_modes_release),false)
   or not exists(select from public.rooms where id=new.room_id and lifecycle_contract_version=2) then
   raise exception 'ROOM_MODES_V2_NOT_READY';
  end if;
 elsif new.best_of=1 then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
 return new;
end $$;
create or replace function public.capture_started_legacy_game() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if exists(select from public.room_series where id=new.series_id and rules_version=1) then
  perform public.capture_legacy_game_roster(new.id,'legacy_start_capture');
 end if;
 return new;
end $$;
commit;
