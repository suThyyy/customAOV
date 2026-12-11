import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres();
const db = cluster.db;
const call = async (name, ...args) => (await db.query(`select public.${name}(${args.map((_, i) => `$${i + 1}`).join(',')}) v`, args)).rows[0].v;
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms', '20261211_13_room_discovery']) await db.query(migration(name));
 await as(db, ids.owner);
 const open = randomUUID(), hidden = randomUUID(), closed = randomUUID();
 await call('create_room_v2', open, 'Phòng mở', 'COMPETITIVE', 3, 'public', 'fun', 'random');
 await call('create_room_v2', hidden, 'Phòng riêng', 'NORMAL', null, 'private', 'fun', 'random');
 await call('create_room_v2', closed, 'Phòng đóng', 'NORMAL', null, 'public', 'fun', 'random');
 const version = async id => (await db.query('select public.read_room_state_v2($1) v', [id])).rows[0].v.version;
 await call('close_room_v2', closed, await version(closed), randomUUID());
 await call('add_room_player_v2', open, await version(open), randomUUID(), 'Khách');
 const list = async () => call('discover_rooms_v2');
 let rows = await list();
 assert.deepEqual(rows.map(r => r.room_id), [open], 'only open public Rooms');
 assert.deepEqual([rows[0].host_name, rows[0].member_count, rows[0].round_state, rows[0].is_member], ['owner', 2, 'idle', true]);
 assert.deepEqual(Object.keys(rows[0]).sort(), ['allocation_mode', 'best_of', 'host_name', 'invite_code', 'is_member', 'lifecycle_contract_version', 'member_count', 'play_style', 'room_id', 'room_mode', 'room_name', 'round_state']);
 await as(db, ids.user);
 assert.equal((await list())[0].is_member, false);
 await call('join_open_room', rows[0].invite_code, 'Người mới');
 rows = await list();
 assert.deepEqual([rows[0].is_member, rows[0].member_count], [true, 3]);
 await call('leave_open_room', open);
 rows = await list();
 assert.deepEqual([rows[0].is_member, rows[0].member_count], [false, 2], 'left members do not count');
 await as(db, null, 'anon');
 await assert.rejects(list(), /permission denied/);
 await as(db, ids.user, 'authenticated', true);
 await assert.rejects(list(), /Permanent account required/);
 await as(db, null, 'postgres');
 const after = (await db.query("select md5(replace(prosrc,E'\\r\\n',E'\\n')) h,proacl::text acl from pg_proc where oid='public.discover_rooms_v2()'::regprocedure")).rows[0];
 await assert.rejects(db.query(migration('20261211_13_room_discovery')), /differs from 20261130_07/);
 await db.query('rollback');
 console.log(`PASS: room discovery (visibility, host, members, round state, membership, access). ${after.h} ${after.acl}`);
} finally { await cluster.stop(); }
