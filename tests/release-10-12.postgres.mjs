// Release scripts for migrations 10-12, on disposable PostgreSQL with Supabase's default client grants.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';
const sql = name => readFileSync(new URL(`../db/verification/release_10_12_${name}.sql`, import.meta.url), 'utf8');
const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const run = async (name, verdict, failing) => {
 await db.query('begin transaction read only');
 const { rows } = await db.query(sql(name));
 await db.query('rollback');
 const failed = rows.filter(r => r.ok !== true).map(r => r.name);
 assert.equal(rows[0].verdict, verdict, JSON.stringify(rows.filter(r => r.ok !== true), null, 1));
 if (failing) for (const name of failing) assert.ok(failed.includes(name), `${name} should fail, got ${failed}`);
 checks++;
 return rows;
};
const broken = async (change, name, failing) => {
 await db.query('begin'); await db.query(change);
 const { rows } = await db.query(sql(name)); await db.query('rollback');
 assert.deepEqual(rows.filter(r => r.ok !== true).map(r => r.name), failing); assert.equal(rows[0].verdict, 'STOP'); checks++;
};
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation']) await db.query(migration(name));
 for (const role of ['anon', 'authenticated', 'service_role']) await db.query(`alter default privileges in schema public grant all on tables to ${role};
  alter default privileges in schema public grant all on sequences to ${role}; alter default privileges in schema public grant all on functions to ${role}`);

 await run('preflight', 'READY');
 await run('postflight', 'STOP');
 await broken("update public.room_modes_release set create_enabled=false", 'preflight', ['02 release gates are on']);
 await broken('create table public.communities()', 'preflight', ['06 not applied yet: table communities']);
 await broken("create or replace function public.require_room_organizer(p_room_id uuid) returns void language plpgsql as $$begin end$$", 'preflight',
  ['03 fingerprint require_room_organizer(uuid)']);
 await broken('alter table public.series_games rename constraint series_games_game_no_check to renamed', 'preflight', ['08 constraint series_games_game_no_check']);

 // Windows clipboards paste CRLF: fingerprints must not depend on it.
 for (const name of ['20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms'])
  await db.query(migration(name).replace(/\r?\n/g, '\r\n'));
 const done = await run('postflight', 'DONE');
 assert.ok(done.length > 90);
 await run('preflight', 'STOP', ['06 not applied yet: table communities']);
 await broken('grant select on public.communities to authenticated', 'postflight', ['04 table private communities']);
 await broken('grant execute on function public.community_add_member(uuid,uuid) to anon', 'postflight', ['02 access community_add_member(uuid,uuid)']);
 await broken('alter table public.community_posts disable row level security', 'postflight', ['04 table private community_posts']);
 await broken("create or replace function public.community_uid() returns uuid language sql stable security definer set search_path=pg_catalog,public as $$ select null::uuid $$",
  'postflight', ['01 source community_uid()']);
 console.log(`PASS: ${checks} release script checks (preflight, CRLF apply, postflight, drift and grant failures detected).`);
} finally { await cluster.stop(); }
