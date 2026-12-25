import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres();
const db = cluster.db;
const call = async (name, ...args) => (await db.query(`select public.${name}(${args.map((_, i) => `$${i + 1}`).join(',')}) v`, args)).rows[0].v;
const page = (query = null, style = null, limit = 20, offset = 0) => call('discover_rooms_page_v2', query, style, limit, offset);
const roomIds = result => result.items.map(r => r.room_id);
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms', '20261211_13_room_discovery',
  '20261225_33_room_discovery_page']) await db.query(migration(name));
 await as(db, ids.owner);
 assert.deepEqual(await page(), { items: [], total: 0 });
 const create = async (name, visibility = 'public', style = 'fun') => {
  const id = randomUUID();
  await call('create_room_v2', id, name, 'NORMAL', null, visibility, style, 'random');
  return id;
 };
 for (let n = 1; n <= 7; n++) await create(`Kèo ${n}`, 'public', n % 2 ? 'fun' : 'tryhard');
 await create('Phòng riêng', 'private');
 const closed = await create('Phòng đóng');
 const version = (await call('read_room_state_v2', closed)).version;
 await call('close_room_v2', closed, version, randomUUID());

 const all = await page();
 assert.equal(all.total, 7, 'only open public Rooms');
 assert.deepEqual(all.items, await call('discover_rooms_v2'), 'same rows, keys and order as the full list');

 // Rooms created at the same moment still have one fixed order.
 await as(db, null, 'postgres');
 await db.query("set session_replication_role=replica; update public.rooms set created_at='2026-12-25T00:00:00Z'; set session_replication_role=origin");
 await as(db, ids.owner);
 const fixed = roomIds(await page());
 assert.deepEqual(fixed, [...fixed].sort());
 const parts = [await page(null, null, 3, 0), await page(null, null, 3, 3), await page(null, null, 3, 6)];
 assert.deepEqual(parts.map(p => [p.items.length, p.total]), [[3, 7], [3, 7], [1, 7]]);
 assert.deepEqual(parts.flatMap(roomIds), fixed, 'no repeated or missing Room');
 assert.deepEqual(await page(null, null, 3, 30), { items: [], total: 7 }, 'past the end keeps the total');

 assert.equal((await page(null, 'fun')).total, 4);
 assert.equal((await page(null, 'tryhard')).total, 3);
 assert.deepEqual((await page('  kèo 3 ')).items.map(r => r.room_name), ['Kèo 3']);
 assert.equal((await page('OWNER')).total, 7, 'Host name matches too');
 assert.equal((await page('owner', 'fun', 2)).total, 4);
 assert.equal((await page('%')).total, 0, 'wildcards are plain text');
 assert.equal((await page('   ')).total, 7);
 assert.equal((await page(null, null, 0, -5)).items.length, 1);
 assert.equal((await page(null, null, null, null)).items.length, 7);
 await assert.rejects(page(null, 'ranked'), /Invalid play style/);

 await as(db, ids.user);
 const seen = (await page()).items[0];
 assert.deepEqual([seen.is_member, seen.member_count], [false, 1]);
 await call('join_open_room', seen.invite_code, 'Người mới');
 const joined = (await page()).items.find(r => r.room_id === seen.room_id);
 assert.deepEqual([joined.is_member, joined.member_count], [true, 2]);

 await as(db, null, 'anon');
 await assert.rejects(page(), /permission denied/);
 await as(db, ids.user, 'authenticated', true);
 await assert.rejects(page(), /Permanent account required/);

 // Limits hold with many Rooms.
 await as(db, null, 'postgres');
 const columns = (await db.query("select string_agg(quote_ident(column_name),',') c from information_schema.columns where table_schema='public' and table_name='rooms' and column_name not in ('id','invite_code','room_name') and is_generated='NEVER'")).rows[0].c;
 await db.query(`set session_replication_role=replica;
  insert into public.rooms(id,invite_code,room_name,${columns}) select gen_random_uuid(),'T'||lpad(n::text,15,'0'),'Tải '||n,${columns}
  from (select * from public.rooms where id='${fixed[0]}') r cross join generate_series(1,2000) n; set session_replication_role=origin`);
 await as(db, ids.owner);
 const started = performance.now();
 const big = await page(null, null, 500, 0);
 const ms = performance.now() - started;
 assert.deepEqual([big.items.length, big.total], [50, 2007], 'at most 50 Rooms per page');
 const before = performance.now();
 const full = await call('discover_rooms_v2');
 const fullMs = performance.now() - before;
 assert.equal(full.length, 2007);
 console.log(`PASS: room discovery page (order, filters, limits, access). 2007 Rooms: page ${ms.toFixed(0)} ms, ${JSON.stringify(big).length} B; full list ${fullMs.toFixed(0)} ms, ${JSON.stringify(full).length} B`);
} finally { await cluster.stop(); }
