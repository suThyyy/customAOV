// Usage: node tests/huy31-foundation.postgres.mjs ../customaov-platform
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { ids, foundation, startLocalPostgres, bootstrap, as, roomFixture, version, startGame, report } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres(process.argv[2] ?? '../customaov-platform');
const db = cluster.db;
let checks = 0;
const equal = (actual, expected, label) => { assert.deepEqual(actual, expected, label); checks++; };
const deny = async (client, sql, args = [], pattern = /permission denied|access denied|account required|organizer|owner/i) => {
 await assert.rejects(client.query(sql, args), pattern); checks++;
};
try {
 await bootstrap(db);
 const fixtures = [];
 for (const bo of [3, 5, 7]) {
  const room = await roomFixture(db, bo);
  const first = await startGame(db, room.id);
  await report(db, room.id, first.id, `legacy-${bo}-1`);
  if (bo === 3) await report(db, room.id, first.id, 'legacy-corrected', 'b', true);
  const second = await startGame(db, room.id);
  fixtures.push({ room, first, second });
 }
 const history = async (client = db) => (await client.query(`select jsonb_build_object(
 'games',(select jsonb_agg(to_jsonb(g) order by id) from public.series_games g),
 'series',(select jsonb_agg(to_jsonb(s)-'rules_version' order by id) from public.room_series s),
 'revisions',(select jsonb_agg(to_jsonb(r) order by id) from public.game_result_revisions r)) as value`)).rows[0].value;
 await as(db, null, 'postgres');
 // Transactional fail-fast: no partially installed columns/tables on malformed history.
 const damaged = fixtures[0].first.series_id;
 const player = (await db.query('delete from public.series_players where series_id=$1 and slot=10 returning *', [damaged])).rows[0];
 await deny(db, foundation(), [], /Malformed legacy/);
 await db.query('rollback');
 equal((await db.query("select to_regclass('public.game_players') as table_name")).rows[0].table_name, null, 'DDL rollback');
 await db.query('insert into public.series_players values($1,$2,$3,$4,$5)', [player.series_id, player.member_id, player.display_name, player.slot, player.team]);
 // Backfill races an already running legacy START. DDL waits on its Room lock,
 // then includes its committed Game; no gap between backfill and capture trigger.
 await as(db, ids.owner);
 const migrationRaceRoom = await roomFixture(db, 3);
 await as(db, null, 'postgres');
 const writer = await cluster.connect();
 const migrationObserver = await cluster.connect();
 await as(writer, ids.owner);
 await writer.query('begin');
 await startGame(writer, migrationRaceRoom.id);
 const before = await history(writer);
 const installing = db.query(foundation()).then(value => ({ value }), error => ({ error }));
 let migrationWaited = false;
 for (let i = 0; i < 100; i++) {
  if ((await migrationObserver.query('select wait_event_type from pg_stat_activity where pid=$1', [db.processID])).rows[0]?.wait_event_type === 'Lock') {
   migrationWaited = true; break;
  }
  await new Promise(ok => setTimeout(ok, 10));
 }
 equal(migrationWaited, true, 'Backfill actually waits for in-flight START');
 await writer.query('commit');
 const installed = await installing;
 if (installed.error) throw installed.error;
 equal(await history(), before, 'All legacy results/assignments/scores/revisions unchanged');
 equal((await db.query('select count(*)::int n from public.game_players')).rows[0].n, 70, 'Every Game including concurrent START backfilled');
 equal((await db.query('select count(*)::int n from public.game_roster_snapshots where sealed and snapshot_origin=$1', ['legacy_series_backfill'])).rows[0].n, 7);
 equal((await db.query('select count(*)::int n from public.game_players where skill_score is not null')).rows[0].n, 0, 'Unknown historical skills not invented');
 for (const { first } of fixtures) {
  const snapshot = (await db.query('select * from public.game_players where game_id=$1 order by slot', [first.id])).rows;
  await db.query("select public.capture_legacy_game_roster($1,'legacy_series_backfill')", [first.id]);
  equal((await db.query('select * from public.game_players where game_id=$1 order by slot', [first.id])).rows, snapshot, 'Idempotent backfill');
 }
 await as(db, ids.owner);
 const f = fixtures[0];
 const read = async () => (await db.query('select public.read_game_roster($1) as value', [f.first.id])).rows[0].value;
 const frozen = await read();
 const caps = (await db.query('select public.read_room_capabilities($1) as value', [f.room.id])).rows[0].value;
 equal(caps.schema_version, 2);
 equal(caps.lifecycle_contract_version, 1);
 equal(caps.v2_mutations_enabled, false);
 equal(caps.hero_lane_timing, 'post_start_until_result_confirmation');
 equal(caps.hero_lane_integration_ready, false);
 await deny(db, "select public.create_series_room('No BO1 yet',1,'private','fun','random')", [], /V2_NOT_READY/);
 await deny(db, 'select public.capture_legacy_game_roster($1,$2)', [f.first.id, 'legacy_series_backfill']);
 for (const sql of [
  "update public.game_players set display_name='changed' where game_id=$1",
  'delete from public.game_players where game_id=$1',
  "insert into public.game_players(game_id,member_id,display_name,slot,team) values($1,gen_random_uuid(),'bad',1,'a')",
  'update public.game_roster_snapshots set sealed=false where game_id=$1',
 ]) await deny(db, sql, [f.first.id]);
 // The mutation prohibition applies to trusted application code too, not just RLS.
 await as(db, null, 'postgres');
 await deny(db, "update public.game_players set team='b' where game_id=$1", [f.first.id], /IMMUTABLE/);
 await deny(db, 'delete from public.game_roster_snapshots where game_id=$1', [f.first.id], /IMMUTABLE/);
 await deny(db, 'update public.rooms set lifecycle_contract_version=2 where id=$1', [f.room.id], /V2_NOT_READY/);
 await deny(db, "update public.rooms set best_of=null,room_mode='NORMAL' where id=$1", [f.room.id], /V2_NOT_READY/);
 // Cross-Room draft references and duplicate active drafts are rejected.
 await db.query('insert into public.room_game_preparations(room_id,planned_game_no) values($1,3)', [f.room.id]);
 await deny(db, 'insert into public.room_game_preparations(room_id,planned_game_no) values($1,3)', [f.room.id], /duplicate key/);
 await deny(db, 'insert into public.room_game_preparations(room_id,series_id,planned_game_no) values($1,$2,3)', [fixtures[1].room.id, f.first.series_id], /different Room/);
 await as(db, ids.user);
 equal((await db.query('select count(*)::int n from public.game_players')).rows[0].n, 0);
 await deny(db, 'select public.read_game_roster($1)', [f.first.id]);
 await deny(db, 'select public.read_room_capabilities($1)', [f.room.id]);
 await deny(db, "select public.create_series_room('User room',3,'private','fun','random')");
 await db.query("select public.join_open_room($1,'Member')", [f.room.invite_code]);
 equal((await read()).players.length, 10);
 await db.query('select public.leave_open_room($1)', [f.room.id]);
 await deny(db, 'select public.read_game_roster($1)', [f.first.id]);
 for (const id of [ids.other, ids.super]) {
  await as(db, id);
  await deny(db, 'select public.start_series_game($1,$2)', [f.room.id, 0]);
  await deny(db, 'select public.read_game_roster($1)', [f.first.id]);
 }
 await as(db, ids.owner, 'authenticated', true);
 equal((await db.query('select count(*)::int n from public.game_players')).rows[0].n, 0);
 await deny(db, 'select public.read_room_capabilities()');
 await as(db, null, 'anon');
 await deny(db, 'select public.read_game_roster($1)', [f.first.id]);
 await as(db, ids.owner);
 equal(await read(), frozen, 'Snapshot survives membership churn');
 // Model the membership-removal POSTCONDITION of future Refresh (not its RPC).
 // Host is a player in this fixture; ownership/access must survive all-ten removal.
 const hostRoom = await roomFixture(db, 3, 9, true);
 const hostGame = await startGame(db, hostRoom.id);
 const hostSnapshot = (await db.query('select public.read_game_roster($1) value', [hostGame.id])).rows[0].value;
 equal(hostSnapshot.snapshot_origin, 'legacy_start_capture');
 await as(db, null, 'postgres');
 await db.query("update public.room_members set status='left',left_at=now() where room_id=$1 and id in (select member_id from public.game_players where game_id=$2)", [hostRoom.id, hostGame.id]);
 await db.query("update public.room_queue_entries set status='removed' where room_id=$1 and status in ('waiting','selected')", [hostRoom.id]);
 equal((await db.query("select count(*)::int n from public.room_members where room_id=$1 and status='active'", [hostRoom.id])).rows[0].n, 0, 'All ten, including Host playing membership, removed');
 await as(db, ids.owner);
 equal((await db.query('select public.read_game_roster($1) value', [hostGame.id])).rows[0].value, hostSnapshot);
 equal((await db.query('select host_user_id from public.rooms where id=$1', [hostRoom.id])).rows[0].host_user_id, ids.owner, 'Owner remains operator without playing membership');
 // PO timing clarification: Hero/Lane remain editable after START, lock after
 // successful result confirmation. Existing HUY-23 SQL is not modified.
 await db.query("select public.assign_series_game($1,$2,$3,'manual',$4)", [hostRoom.id, await version(db, hostRoom.id), hostGame.id,
  JSON.stringify([{ member_id: hostSnapshot.players[0].member_id, hero: 'Heino', lane: 'mid' }])]);
 equal((await db.query('select jsonb_array_length(assignments) n from public.series_games where id=$1', [hostGame.id])).rows[0].n, 1);
 await db.query("select public.assign_series_game($1,$2,$3,'manual','[]')", [hostRoom.id, await version(db, hostRoom.id), hostGame.id]);
 await report(db, hostRoom.id, hostGame.id, 'host-result-confirmed');
 await deny(db, "select public.assign_series_game($1,$2,$3,'manual','[]')", [hostRoom.id, await version(db, hostRoom.id), hostGame.id], /no rows/);
 equal((await db.query('select public.read_game_roster($1) value', [hostGame.id])).rows[0].value, hostSnapshot, 'Hero/Lane setup never changes START roster');
 // Complete all legacy formats under the new capture hook; lifecycle is still v1.
 for (const { room, first, second } of fixtures) {
  let game = second;
  let state;
  do {
   state = await report(db, room.id, game.id, `post-migration-${room.best_of}-${game.game_no}`);
   const roster = (await db.query('select public.read_game_roster($1) value', [game.id])).rows[0].value;
   equal(roster.players.length, 10);
   equal(roster.players.filter(p => p.team === 'a').length, 5);
   if (!state.complete) game = await startGame(db, room.id);
  } while (!state.complete);
  equal(state.blue_wins, Math.floor(room.best_of / 2) + 1, `BO${room.best_of} regression`);
  await deny(db, 'select public.start_series_game($1,$2)', [room.id, await version(db, room.id)], /not preparing/);
  equal((await db.query('select public.read_game_roster($1) value', [first.id])).rows[0].value.players.length, 10);
 }
 // Actual two-connection Room-lock race, not Promise.all on one connection.
 const raceRoom = await roomFixture(db, 3);
 const v = await version(db, raceRoom.id);
 const b = await cluster.connect();
 const observer = await cluster.connect();
 await as(b, ids.owner);
 await db.query('begin');
 const started = (await db.query('select * from public.start_series_game($1,$2)', [raceRoom.id, v])).rows[0];
 const blocked = b.query('select * from public.start_series_game($1,$2)', [raceRoom.id, v])
  .then(value => ({ value }), error => ({ error }));
 let waiting = false;
 for (let i = 0; i < 40; i++) {
  const row = (await observer.query('select wait_event_type from pg_stat_activity where pid=$1', [b.processID])).rows[0];
  if (row?.wait_event_type === 'Lock') { waiting = true; break; }
  await new Promise(ok => setTimeout(ok, 10));
 }
 equal(waiting, true, 'Second Host connection actually blocked on PostgreSQL lock');
 await db.query('commit');
 const lost = await blocked;
 equal(lost.error?.code, '40001', 'Stale concurrent START rejected');
 equal((await db.query('select count(*)::int n from public.series_games where series_id=$1', [started.series_id])).rows[0].n, 1);
 equal((await db.query('select count(*)::int n from public.game_players where game_id=$1', [started.id])).rows[0].n, 10);
 // Legacy next-Game START must roll back if capture discovers corrupted history.
 const invalidRoom = await roomFixture(db, 3);
 const validFirst = await startGame(db, invalidRoom.id);
 await report(db, invalidRoom.id, validFirst.id, 'before-corrupt-source');
 const expectedVersion = await version(db, invalidRoom.id);
 await as(db, null, 'postgres');
 const missing = (await db.query('delete from public.series_players where series_id=$1 and slot=10 returning *', [validFirst.series_id])).rows[0];
 await as(db, ids.owner);
 await deny(db, 'select public.start_series_game($1,$2)', [invalidRoom.id, expectedVersion], /Malformed legacy/);
 equal(await version(db, invalidRoom.id), expectedVersion, 'Failed capture rolls back version increment');
 equal((await db.query('select count(*)::int n from public.series_games where series_id=$1', [validFirst.series_id])).rows[0].n, 1, 'No orphan Game from failed capture');
 await as(db, null, 'postgres');
 await db.query('insert into public.series_players values($1,$2,$3,$4,$5)', [missing.series_id, missing.member_id, missing.display_name, missing.slot, missing.team]);
 // A failed late START leaves neither orphan Game nor unsealed header.
 await as(db, null, 'postgres');
 equal((await db.query('select count(*)::int n from public.game_roster_snapshots where not sealed')).rows[0].n, 0);
 const beforeDenied = (await db.query('select count(*)::int n from public.series_games')).rows[0].n;
 await as(db, ids.user);
 await deny(db, 'select public.start_series_game($1,$2)', [raceRoom.id, await version(observer, raceRoom.id)]);
 await as(db, null, 'postgres');
 equal((await db.query('select count(*)::int n from public.series_games')).rows[0].n, beforeDenied);
 const postflight = await db.query(readFileSync(new URL('../db/verification/huy31_foundation_postflight.sql', import.meta.url), 'utf8'));
 for (const result of postflight) for (const row of result.rows) equal(row.passes, true, 'Read-only postflight metadata');
 console.log(`PASS: ${checks} assertions, native disposable PostgreSQL, backfill/RLS/RPC/roles/BO3/5/7/two-connection lock race.`);
 console.log('LIMIT: migration02 Production fingerprint gate unavailable; unchanged helper + guarded historical-source fixture used. V2 lifecycle and Hero/Lane contract are NOT enabled.');
} finally { await cluster.stop(); }
