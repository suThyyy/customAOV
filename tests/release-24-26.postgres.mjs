// Release scripts for migrations 24-26, on disposable PostgreSQL with Supabase's default client grants.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { migration, startLocalPostgres, bootstrap, as, ids } from './helpers/huy31-local-postgres.mjs';
const sql = name => readFileSync(new URL(`../db/verification/release_24_26_${name}.sql`, import.meta.url), 'utf8');
const release = ['20261222_24_platform_admin_accounts', '20261222_25_platform_admin_config', '20261222_26_platform_admin_moderation'];
const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const read = async name => {
 await db.query('begin transaction read only');
 try { return (await db.query(sql(name))).rows; } finally { await db.query('rollback'); }
};
const bad = rows => rows.filter(r => r.ok !== true).map(r => r.name);
const run = async (name, verdict) => {
 const rows = await read(name);
 assert.equal(rows[0].verdict, verdict, JSON.stringify(rows.filter(r => r.ok !== true), null, 1)); checks++;
 return rows;
};
const broken = async (change, name, failing) => {
 await db.query('begin'); await db.query(change);
 const { rows } = await db.query(sql(name)); await db.query('rollback');
 assert.deepEqual(bad(rows), failing); assert.equal(rows[0].verdict, 'STOP'); checks++;
};
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column email_confirmed_at timestamptz');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms', '20261211_13_room_discovery',
  '20261218_14_team_tournament_schema', '20261218_15_competition_graph', '20261218_16_competition_commands', '20261218_17_competition_progression',
  '20261218_18_competition_rooms', '20261218_19_competition_reads', '20261221_20_competition_historical_snapshot_room_phase',
  '20261222_21_competition_roster_lock', '20261222_22_room_turns', '20261222_23_room_broadcast'])
  await db.query(migration(name).replace(/^select public\.competition_assert_core\([^)]*\);/gm, ''));
 for (const role of ['anon', 'authenticated', 'service_role']) await db.query(`alter default privileges in schema public grant all on tables to ${role};
  alter default privileges in schema public grant all on sequences to ${role}; alter default privileges in schema public grant all on functions to ${role}`);

 assert.deepEqual(bad(await run('preflight', 'STOP')), ['12 at least one approved Super Admin with a verified email']);
 await db.query('update auth.users set email_confirmed_at=now() where id=$1', [ids.super]);
 const before = await run('preflight', 'READY');
 await broken('update public.room_modes_release set create_enabled=false', 'preflight', ['02 release gates are on']);
 await broken('create table public.announcements()', 'preflight', ['07 not applied yet: table announcements']);
 await broken('create function public.platform_log() returns void language sql as $$ select $$', 'preflight', ['08 no name clash: functions']);
 await broken('create role other; grant create on schema public to other; create table public.stray(); alter table public.stray owner to other', 'preflight', ['09 every public table is owned by postgres']);
 await broken(`do $$ begin execute replace(pg_get_functiondef('public.request_game_uid_change(text)'::regprocedure),'interval ''30 days''','interval ''31 days'''); end $$`,
  'preflight', ['04 patch anchor request_game_uid_change(text)']);
 await broken(`do $$ begin execute replace(pg_get_functiondef('public.read_broadcast(uuid)'::regprocedure),'select ','select  '); end $$`, 'preflight', ['03 fingerprint read_broadcast(uuid)']);

 // A failure in the middle of a file must leave nothing behind.
 await assert.rejects(db.query(migration(release[0]).replace(/\ncommit;\s*$/, '\nselect 1/0;\ncommit;')), /division by zero/);
 await db.query('rollback'); await run('preflight', 'READY');
 await assert.rejects(db.query(migration(release[1])), /Apply 20261222_24 first/); await db.query('rollback');
 await assert.rejects(db.query(migration(release[2])), /Apply 20261222_25 first/); await db.query('rollback');

 // The SQL Editor pastes CRLF: fingerprints must not depend on it.
 for (const name of release) await db.query(migration(name).replace(/\r?\n/g, '\r\n'));
 const after = await run('postflight', 'DONE');
 const info = rows => rows.find(r => r.name.startsWith('90 ')).detail;
 assert.equal(info(after), info(before));
 assert.equal((await read('preflight'))[0].verdict, 'STOP');
 for (const name of release) { await assert.rejects(db.query(migration(name)), /already exists/, 'a second run changes nothing'); await db.query('rollback'); }
 await run('postflight', 'DONE');
 await broken('grant select on public.admin_audit to authenticated', 'postflight', ['04 table private admin_audit']);
 await broken('grant execute on function public.platform_log(uuid,text,text,text,text,text,text,text,jsonb) to anon', 'postflight', ['02 access platform_log(uuid,text,text,text,text,text,text,text,jsonb)']);
 await broken('alter table public.app_settings disable row level security', 'postflight', ['04 table private app_settings']);
 await broken('create table public.later(id int)', 'postflight', ['06 write guard covers every public table']);
 await broken('alter table public.rooms disable trigger a0_platform_write_guard', 'postflight', ['06 write guard covers every public table']);
 await broken('alter table auth.users disable trigger platform_registration', 'postflight', ['07 trigger auth.users.platform_registration']);
 await broken("create or replace function public.require_super_admin() returns uuid language sql security definer set search_path=pg_catalog,public as $$ select auth.uid() $$",
  'postflight', ['01 source require_super_admin()']);
 console.log(`PASS: ${checks} release script checks (${before.length} preflight and ${after.length} postflight rows; CRLF apply, rollback, wrong order, second run, drift and grant failures).`);
} finally { await cluster.stop(); }
