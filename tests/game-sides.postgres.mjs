// Disposable native PostgreSQL only: npm run test:game-sides
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const eq = (a, b, message) => { assert.deepEqual(a, b, message); checks++; };
const reject = async (work, check) => { await assert.rejects(work, check); checks++; };
const call = async (name, ...args) => (await db.query(
 `select public.${name}(${args.map((_, i) => `$${i + 1}`).join(',')}) value`,
 args.map(v => v && typeof v === 'object' ? JSON.stringify(v) : v))).rows[0].value;
const verify = async (name, verdict) => {
 const sql = readFileSync(new URL(`../db/verification/release_32_${name}.sql`, import.meta.url), 'utf8');
 await db.query('begin transaction read only');
 let rows;
 try { rows = (await db.query(sql)).rows; } finally { await db.query('rollback'); }
 eq(rows[0].verdict, verdict, `${name}: ${JSON.stringify(rows.filter(r => !r.ok))}`);
 return rows.filter(r => !r.ok).map(r => r.name);
};
const brokenPostflight = async (change, failed) => {
 await db.query('begin');
 try {
  await db.query(change);
  const sql = readFileSync(new URL('../db/verification/release_32_postflight.sql', import.meta.url), 'utf8');
  eq((await db.query(sql)).rows.filter(r => !r.ok).map(r => r.name), failed);
 } finally { await db.query('rollback'); }
};

try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column if not exists email_confirmed_at timestamptz');
 for (const name of [
  '20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms',
  '20261211_13_room_discovery', '20261218_14_team_tournament_schema', '20261218_15_competition_graph',
  '20261218_16_competition_commands', '20261218_17_competition_progression', '20261218_18_competition_rooms',
  '20261218_19_competition_reads', '20261221_20_competition_historical_snapshot_room_phase',
  '20261222_21_competition_roster_lock', '20261222_22_room_turns', '20261222_23_room_broadcast',
  '20261222_24_platform_admin_accounts', '20261222_25_platform_admin_config', '20261222_26_platform_admin_moderation',
  '20261225_24_room_stage_flow',
 ]) {
  const sql = migration(name).replace(/^select public\.competition_assert_core\([^)]*\);/gm, '');
  try { await db.query(sql); } catch (e) { throw new Error(`${name}: ${e.message}`); }
 }
 for (const role of ['anon', 'authenticated', 'service_role']) {
  await db.query(`alter default privileges in schema public grant all on functions to ${role}`);
  await db.query(`alter default privileges in schema public grant all on tables to ${role}`);
 }

 await verify('preflight', 'READY');
 await verify('postflight', 'STOP');
 await db.query(migration('20261225_32_game_sides').replace(/\r?\n/g, '\r\n'));
 await verify('postflight', 'DONE');
 eq(await verify('preflight', 'STOP'), ['not applied yet']);
 await reject(db.query(migration('20261225_32_game_sides')), /already applied/);
 await db.query('rollback');
 await brokenPostflight('grant select on public.competition_game_sides to authenticated', ['table private']);
 await brokenPostflight('grant execute on function public.set_competition_game_side(uuid,bigint,uuid,text) to anon',
  ['grants set_competition_game_side(uuid,bigint,uuid,text)']);

 // ---------- A BO3 tournament match between two full teams ----------
 const [community, teamA, teamB, cup, stranger] = Array.from({ length: 5 }, () => randomUUID());
 const extra = Array.from({ length: 8 }, () => randomUUID());
 await as(db, ids.owner);
 const room = (await call('create_room_v2', randomUUID(), 'Cup match', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 const casual = (await call('create_room_v2', randomUUID(), 'Casual room', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 await as(db, null, 'postgres');
 await db.query('begin');
 for (const [i, id] of [...extra, stranger].entries()) await db.query('insert into auth.users(id,email) values($1,$2)', [id, `side-${i}@example.invalid`]);
 await db.query("insert into public.communities(id,name,join_mode,owner_id) values($1,'Sides','open',$2)", [community, ids.owner]);
 await db.query("insert into public.community_members(community_id,user_id,role) values($1,$2,'owner')", [community, ids.owner]);
 for (const id of [ids.user, ...extra]) await db.query("insert into public.community_members(community_id,user_id,role) values($1,$2,'member')", [community, id]);
 await db.query('insert into public.competition_teams(id,community_id,name,captain_id) values($1,$3,$4,$6),($2,$3,$5,$7)',
  [teamA, teamB, community, 'Team A', 'Team B', ids.owner, ids.user]);
 const lines = { a: [ids.owner, ...extra.slice(0, 4)], b: [ids.user, ...extra.slice(4)] };
 for (const [team, list] of [[teamA, lines.a], [teamB, lines.b]]) for (const id of list) {
  await db.query('insert into public.competition_team_members(team_id,community_id,account_id) values($1,$2,$3)', [team, community, id]);
 }
 await db.query("insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format,state,graph,placements) values($1,$2,$3,'Cup','INTERNAL','SE','READY',$4,$5)",
  [cup, community, ids.owner,
   JSON.stringify({ count: 2, final: 'T9', nodes: [{ id: 'T1', sources: [{ kind: 'INITIAL', slot: 1 }, { kind: 'INITIAL', slot: 2 }] }] }),
   JSON.stringify({ 1: teamA, 2: teamB })]);
 await db.query("insert into public.competition_registrations(tournament_id,team_id,status,team_name,team_logo,submitted_by) values($1,$2,'approved','Team A','',$4),($1,$3,'approved','Team B','',$4)",
  [cup, teamA, teamB, ids.owner]);
 await db.query("insert into public.competition_matches(tournament_id,node_id,graph_version,team_a,team_b,best_of) values($1,'T1',0,$2,$3,3)", [cup, teamA, teamB]);
 await db.query("update public.rooms set competition_tournament_id=$2,competition_node_id='T1',competition_team_a_id=$3,competition_team_b_id=$4 where id=$1", [room, cup, teamA, teamB]);
 await db.query("update public.competition_matches set room_id=$2 where tournament_id=$1", [cup, room]);
 await db.query('commit');

 const version = async () => (await call('read_competition_room', room)).version;
 const side = async (blue, id = randomUUID(), v) => call('set_competition_game_side', room, v ?? await version(), id, blue);
 const sides = () => call('read_competition_game_sides', room);
 const play = async action => call('command_competition_room', room, await version(), randomUUID(), action);
 const lineup = { type: 'lineup', players: ['a', 'b'].flatMap(s => lines[s].map((account_id, i) => ({ account_id, side: s, slot: i + 1 }))) };

 // ---------- Access ----------
 await as(db, ids.owner);
 eq(await sides(), []);
 const v0 = await version();
 await as(db, ids.user);
 eq(await sides(), [], 'team members can read');
 await reject(side('b'), /NOT_BTC/);
 await as(db, stranger);
 await reject(sides(), /NOT_ALLOWED/);
 await reject(call('set_competition_game_side', room, v0, randomUUID(), 'b'), /NOT_BTC/);
 for (const role of ['anon', 'service_role']) {
  await as(db, null, role);
  await reject(sides(), /permission denied/);
  await reject(call('set_competition_game_side', room, v0, randomUUID(), 'b'), /permission denied/);
 }
 for (const role of ['anon', 'authenticated', 'service_role']) {
  await as(db, ids.owner, role);
  await reject(db.query('select * from public.competition_game_sides'), /permission denied/);
  await reject(db.query("insert into public.competition_game_sides values($1,1,'b',$2)", [room, ids.owner]), /permission denied/);
 }

 // ---------- Input, version and receipts ----------
 await as(db, ids.owner);
 for (const bad of [null, '', 'c', 'A']) await reject(side(bad), /INVALID_INPUT/);
 await reject(side('b', null), /INVALID_INPUT/);
 await reject(call('set_competition_game_side', casual, 0, randomUUID(), 'b'), /NOT_TOURNAMENT_ROOM/);
 await reject(call('read_competition_game_sides', casual), /NOT_FOUND/);
 await reject(call('read_competition_game_sides', randomUUID()), /NOT_FOUND/);
 await reject(side('b', randomUUID(), Number(v0) + 5), e => e.code === '40001');
 await reject(call('set_competition_game_side', room, null, randomUUID(), 'b'), /STALE_VERSION/);
 const command = randomUUID(), v1 = await version();
 const first = await side('a', command, v1);
 eq([first.game_no, first.blue_side, first.replayed, Number(first.version)], [1, 'a', false, Number(v1) + 1]);
 eq((await side('a', command, v1)).replayed, true);
 eq(Number(await version()), Number(v1) + 1, 'a replay does not bump the version');
 await reject(side('b', command, v1), /COMMAND_MISMATCH/);

 // ---------- Games ----------
 await play(lineup);
 await side('b');
 eq(await sides(), [{ game_no: 1, blue_side: 'b' }], 'choosing again replaces the choice of the same Game');
 const g1 = (await play({ type: 'start' })).game_id;
 const roster = async () => JSON.stringify((await call('read_competition_room', room)).active_game.roster);
 const before = await roster();
 eq((await side('a')).game_no, 1, 'sides may still change while the Game runs');
 await side('b');
 eq(await roster(), before, 'team letters and snapshots stay the same');
 await play({ type: 'result', game_id: g1, match_id: null, winner: 'a', confirm: true });
 const afterG1 = await call('read_competition_room', room);
 eq([afterG1.official_score.a, afterG1.official_score.b], [1, 0], 'the winner is a team, not a side');
 eq((await side('a')).game_no, 2);
 eq(await sides(), [{ game_no: 1, blue_side: 'b' }, { game_no: 2, blue_side: 'a' }], 'the finished Game keeps its side');

 // ---------- Platform guards ----------
 await as(db, null, 'postgres');
 await db.query('begin');
 await db.query("insert into public.account_restrictions(user_id,kind,reason,created_by) values($1,'lock','fixture reason',$2)", [ids.owner, ids.super]).catch(async e => { throw new Error('restriction fixture: ' + e.message); });
 await db.query('commit');
 await as(db, ids.owner);
 await reject(side('b'), /account_locked/);
 await as(db, null, 'postgres');
 await db.query('delete from public.account_restrictions where user_id=$1', [ids.owner]);

 // ---------- Finished match and closed room ----------
 await as(db, ids.owner);
 const g2 = (await play({ type: 'start' })).game_id;
 await play({ type: 'result', game_id: g2, match_id: null, winner: 'a', confirm: true });
 await reject(side('b'), /SERIES_FINALIZED|ROOM_CLOSED/);
 eq((await sides()).length, 2);
 await as(db, null, 'postgres');
 eq((await db.query('select count(*)::int n from public.competition_receipts where payload->\'action\'->>\'type\'=\'side\'')).rows[0].n, 5);
 console.log(`Migration 32 game sides: ${checks} checks passed`);
} finally {
 await cluster.stop();
}
