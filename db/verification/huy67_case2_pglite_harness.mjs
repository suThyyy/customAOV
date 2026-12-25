// Local embedded PostgreSQL 17 (PGlite) harness for HUY-67 Case 2 verification.
// Bootstraps minimal Supabase-like base tables, applies 0003 + new Case 2 migration,
// then runs huy67_case2_seed_test_rollback.sql (BEGIN ... ROLLBACK, no persistence).
// Usage (from customaov-platform, where @electric-sql/pglite is installed):
//   node "D:\DH\LIQI\customAOV\db\verification\huy67_case2_pglite_harness.mjs"
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

// Run from customaov-platform (where @electric-sql/pglite is installed).
const { PGlite } = createRequire(path.join(process.cwd(), 'package.json'))('@electric-sql/pglite')
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const db = new PGlite()
await db.waitReady

const baseSchema = `
create schema if not exists auth;
create role anon;
create role authenticated;
create role service_role;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create or replace function auth.role() returns text language sql stable as $$ select nullif(current_setting('request.jwt.claim.role', true), '')::text $$;
create table auth.users (id uuid primary key);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'player' check (role in ('player','organizer','admin')),
  display_name text, avatar_url text, bio text,
  created_at timestamptz not null default now()
);
create table public.game_profiles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  ingame_name text not null,
  game_uid text, world_id int,
  current_tier text, current_rank text,
  main_roles text[] not null default '{}',
  system_mmr int not null default 1000,
  uid_changed_at timestamptz, uid_change_available_at timestamptz,
  created_at timestamptz not null default now()
);
create table public.community_events (id uuid primary key, community_id uuid);
create table public.competition_tournaments (id uuid primary key, community_id uuid, btc_id uuid, name text, state text, format text, scope text);
create table public.competition_matches (tournament_id uuid references public.competition_tournaments(id), node_id text, graph_version int, best_of int, primary key (tournament_id, node_id));
create table public.rooms (
  id uuid primary key, host_user_id uuid, invite_code text, status text, room_name text,
  best_of int, visibility text, play_style text, allocation_mode text, room_mode text,
  community_event_id uuid unique references public.community_events(id),
  competition_tournament_id uuid references public.competition_tournaments(id),
  competition_node_id text, competition_team_a_id uuid, competition_team_b_id uuid
);
create table public.room_series (
  id uuid primary key, room_id uuid references public.rooms(id),
  round_no int, best_of int, rules_version int
);
create table public.room_members (
  id uuid primary key, room_id uuid references public.rooms(id),
  user_id uuid, member_kind text, display_name text, status text
);
create table public.series_players (
  series_id uuid references public.room_series(id), member_id uuid references public.room_members(id),
  display_name text, slot int, team text
);
create table public.series_games (
  id uuid primary key, series_id uuid references public.room_series(id),
  game_no int, started_at timestamptz, ended_at timestamptz, confirmed_at timestamptz, confirmed_by uuid,
  cancelled_at timestamptz, winner text, assignments jsonb not null default '[]'::jsonb
);
create table public.game_roster_snapshots (
  game_id uuid, room_id uuid, snapshot_origin text, sealed boolean
);
create table public.game_players (
  id uuid primary key default gen_random_uuid(),
  game_id uuid references public.series_games(id),
  member_id uuid references public.room_members(id),
  display_name text, slot int, team text,
  game_uid text, world_id int
);
-- Reproduces prod's capture_started_game (20261130_01) so 0003's game_players_uid runs.
create function public.capture_started_legacy_game() returns trigger
language plpgsql as $$
begin
  if (select count(*) from public.series_players where series_id = new.series_id) <> 10
     or (select count(*) from public.series_players where series_id = new.series_id and team = 'a') <> 5
     or (select count(*) from public.series_players where series_id = new.series_id and team = 'b') <> 5 then
    raise exception 'Malformed legacy Series roster: %', new.series_id;
  end if;
  insert into public.game_roster_snapshots(game_id, room_id, snapshot_origin)
  values (new.id, (select room_id from public.room_series where id = new.series_id), 'legacy_start_capture');
  insert into public.game_players(game_id, member_id, display_name, slot, team)
  select new.id, member_id, display_name, slot, team
  from public.series_players where series_id = new.series_id;
  update public.game_roster_snapshots set sealed = true where game_id = new.id;
  return new;
end $$;
create trigger capture_started_game after insert on public.series_games
for each row execute function public.capture_started_legacy_game();
create table public.dim_heroes (
  id serial primary key, hero_name text, primary_role text, game_hero_id int unique,
  slug text, avatar_url text, roles text[] not null default '{}', skins_count int
);
create table public.dim_items (
  id serial primary key, item_name text, game_item_id int unique,
  slug text, icon_url text, category text, price_gold int
);

-- Seed the 10 existing auth users / game_profiles expected by the prod-compatible test.
insert into auth.users (id) values
  ('c9e3bc61-37cd-46b9-8d5a-826714926204'),
  ('708b6a82-ef38-4321-b925-d38afced35f8'),
  ('5eed0000-0000-4000-8000-000000000001'),
  ('5eed0000-0000-4000-8000-000000000002'),
  ('5eed0000-0000-4000-8000-000000000003'),
  ('5eed0000-0000-4000-8000-000000000004'),
  ('5eed0000-0000-4000-8000-000000000005'),
  ('5eed0000-0000-4000-8000-000000000006'),
  ('5eed0000-0000-4000-8000-000000000007'),
  ('5eed0000-0000-4000-8000-000000000008'),
  ('1cba6ba1-7528-46ba-ae2e-9541b804013d');
insert into public.profiles (id, role) select id, 'player' from auth.users;
insert into public.game_profiles (user_id, ingame_name)
select id, 'seed-' || substring(id::text from 1 for 8) from auth.users where id <> '1cba6ba1-7528-46ba-ae2e-9541b804013d';
`

// 0003 is an already-applied ledger file; its leading replay-guard DO block lost
// its dollar quotes in the historical export. Strip only that guard for local replay.
const sql0003 = readFileSync(`${ROOT}/db/migrations/20261222_01_game_match_history_v1.sql`, 'utf8')
  .replace(/DO\s*\r?\nBEGIN[\s\S]*?END ;\s*/, '')

const steps = [
  ['base schema', baseSchema],
  ['0003 migration (local replay)', sql0003],
  ['Case 2 migration', readFileSync(`${ROOT}/db/migrations/20261224_01_game_match_history_case2.sql`, 'utf8')],
  ['seed test (rollback)', readFileSync(`${ROOT}/db/verification/huy67_case2_seed_test_rollback.sql`, 'utf8')],
]

let failed = false
for (const [label, sql] of steps) {
  try {
    const parts = label.startsWith('seed test') || label === 'base schema'
      ? [sql]
      : sql.split('--> statement-breakpoint')
    let lastRes = []
    for (let i = 0; i < parts.length; i++) {
      try {
        lastRes = await db.exec(parts[i])
      } catch (err) {
        throw new Error(`${err.message} (statement #${i + 1}: ${parts[i].trim().slice(0, 120).replace(/\s+/g, ' ')})`)
      }
    }
    console.log(`[OK] ${label}`)
    if (label.startsWith('seed test')) {
      for (const r of lastRes) {
        if (!Array.isArray(r.rows)) continue
        for (const row of r.rows) {
          console.log(`${row.ok ? 'PASS' : 'FAIL'}  ${row.step}  ${JSON.stringify(row.detail)}`)
          if (!row.ok) failed = true
        }
      }
    }
  } catch (err) {
    console.error(`[FAIL] ${label}:`, err)
    failed = true
    break
  }
}

await db.close()
if (failed) process.exit(1)
