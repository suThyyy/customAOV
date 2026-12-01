// Audit measurements only: fresh native loopback PostgreSQL, never a database URL.
import assert from 'node:assert/strict';
import { performance } from 'node:perf_hooks';
import { readFileSync } from 'node:fs';
import { bootstrap, as, ids, foundation, migration, startLocalPostgres } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres(process.argv[2] ?? '../customaov-platform');
const db = cluster.db;
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query(readFileSync(new URL('../db/verification/room_modes_production_inventory.sql',import.meta.url),'utf8'));
 console.log('PASS: catalog export executes in read-only transaction on local fixture; no application rows exported.');
 const rooms = 1000;
 await db.query(`insert into public.rooms(id,host_user_id,invite_code,room_name,best_of,play_style,allocation_mode)
 select md5('audit-room-'||n)::uuid,$1,'audit-invite-'||n,'Synthetic audit',7,'fun','random' from generate_series(1,$2::integer) n`, [ids.owner, rooms]);
 await db.query(`insert into public.room_series(id,room_id,round_no,best_of,complete,blue_wins,red_wins)
 select md5('audit-series-'||n)::uuid,md5('audit-room-'||n)::uuid,1,7,true,4,3 from generate_series(1,$1::integer) n`, [rooms]);
 await db.query(`insert into public.series_players(series_id,member_id,display_name,slot,team)
 select id,md5(id::text||slot)::uuid,'Synthetic player '||slot,slot,case when slot<=5 then 'a' else 'b' end
 from public.room_series cross join generate_series(1,10) slot`);
 await db.query(`insert into public.series_games(series_id,game_no,ended_at,match_id,winner)
 select id,n,now(),'audit-'||id||'-'||n,case when n in (1,3,5,7) then 'a' else 'b' end
 from public.room_series cross join generate_series(1,7) n`);
 const holder = await cluster.connect();
 await holder.query('begin');
 await holder.query('select 1 from public.rooms limit 1');
 await db.query("set lock_timeout='200ms'; set statement_timeout='120s'");
 let began = performance.now();
 await assert.rejects(db.query(foundation()), e => e.code === '55P03');
 console.log(JSON.stringify({ lockTimeoutMs: Math.round(performance.now()-began), rollback: true }));
 await db.query('rollback');
 assert.equal((await db.query("select to_regclass('public.game_players') t")).rows[0].t, null);
 await holder.query('rollback');
 await db.query('grant all on sequence public.room_queue_entries_queue_seq_seq,public.game_result_revisions_id_seq to anon,authenticated');
 const before = (await db.query("select pg_current_wal_insert_lsn() lsn")).rows[0].lsn;
 began = performance.now();
 await db.query(foundation());
 assert.equal((await db.query("select has_sequence_privilege('anon','public.room_queue_entries_queue_seq_seq','UPDATE') a,has_sequence_privilege('authenticated','public.game_result_revisions_id_seq','USAGE') b")).rows[0].a,false);
 assert.equal((await db.query("select has_sequence_privilege('authenticated','public.game_result_revisions_id_seq','USAGE') b")).rows[0].b,false);
 const duration = Math.round(performance.now()-began);
 const metrics = (await db.query(`select
 (select count(*) from public.game_roster_snapshots where sealed) snapshots,
 (select count(*) from public.game_players) players,
 pg_total_relation_size('public.game_players') player_bytes,
 pg_wal_lsn_diff(pg_current_wal_insert_lsn(),$1::pg_lsn) wal_bytes`, [before])).rows[0];
 assert.equal(Number(metrics.snapshots),7000); assert.equal(Number(metrics.players),70000);
 console.log(JSON.stringify({ rooms, games:7000, backfillTransactionMs:duration, ...metrics }));
 for (const file of ['02_room_modes_v2_schema','03_room_commands_security','04_room_preparation_queue','05_games_results_assignments','06_normal_match_rotation']) await db.query(migration('20261130_'+file));
 const inventory = async () => (await db.query(`select oid,oid::regprocedure::text signature,prosrc,
 to_jsonb(p)-'prosrc' metadata from pg_proc p where pronamespace='public'::regnamespace`)).rows;
 const original = await inventory();
 const originalDefinition=(await db.query("select pg_get_functiondef('public.close_open_room(uuid)'::regprocedure) d")).rows[0].d;
 await db.query(originalDefinition.replace('begin', '-- begin misleading comment\nbegin'));
 await assert.rejects(db.query(migration('20261130_07_room_reads_legacy_compat')), /Unreviewed or ambiguous/);
 await db.query('rollback');
 assert.equal((await db.query("select to_regprocedure('public.room_modes_require_legacy(uuid)') f")).rows[0].f,null);
 await db.query(originalDefinition);
 await db.query(originalDefinition.replace('begin','begin\n -- unexpected semantic-source drift'));
 await assert.rejects(db.query(migration('20261130_07_room_reads_legacy_compat')),/ambiguous|source drift/);
 await db.query('rollback');
 await db.query(originalDefinition.replace('return closed_room','return closed_room /* drift */'));
 await assert.rejects(db.query(migration('20261130_07_room_reads_legacy_compat')),/source drift/);
 await db.query('rollback');
 await db.query(originalDefinition);
 await db.query(migration('20261130_07_room_reads_legacy_compat'));
 const after = await inventory();
 let rewritten=0;
 for (const entry of after.filter(p => original.some(o => o.oid===p.oid) && p.prosrc.includes('perform public.room_modes_require_legacy(p_room_id);'))) {
  const previous=original.find(p=>p.oid===entry.oid);
  assert.deepEqual(entry.metadata,previous.metadata,entry.signature+' OID/ACL/owner/config preserved');
  const stripped=entry.prosrc.replace('\n perform public.room_modes_require_legacy(p_room_id);','')
   .replace("\n if p_correct and (select results_locked from public.room_modes_release) then raise exception 'RESULT_FINALIZED'; end if;",'');
  assert.equal(stripped,previous.prosrc,entry.signature+' original body preserved'); rewritten++;
 }
 assert.equal(rewritten,15);
 console.log(`PASS: ${rewritten} local legacy definitions retain OID/ACL/owner/config and original body. NOT Production fingerprint parity.`);
 console.log('PASS: ambiguous BEGIN comment rejected; complete migration07 rollback; historical function restored only in disposable fixture.');
 // A broken capture must appear in postflight, not disappear through an INNER JOIN.
 await db.query('begin');
 await db.query('alter table public.series_games disable trigger capture_started_game');
 await db.query(`insert into public.rooms(host_user_id,invite_code) values($1,'audit-missing-header-room')`,[ids.owner]);
 await db.query(`insert into public.room_series(room_id,round_no,best_of)
 select id,1,3 from public.rooms where invite_code='audit-missing-header-room'`);
 await db.query(`insert into public.series_games(series_id,game_no)
 select s.id,1 from public.room_series s join public.rooms r on r.id=s.room_id where invite_code='audit-missing-header-room'`);
 const postflight=await db.query(readFileSync(new URL('../db/verification/room_modes_v2_postflight.sql',import.meta.url),'utf8'));
 assert.equal(postflight[1].rows.filter(r=>!r.roster_valid).length,1);
 await db.query('rollback');
 console.log('PASS: v2 postflight detects missing snapshot header (local fault injection rolled back).');
 // Demonstrate why finding an arbitrary BEGIN token cannot constitute a fingerprint gate.
 const misleading = "\n-- begin legacy comment\nbegin\n return;\nend";
 const changed=(await db.query("select regexp_replace($1,'\\mbegin\\M','begin'||E'\\n perform public.room_modes_require_legacy(p_room_id);','i') body",[misleading])).rows[0].body;
 assert.ok(changed.indexOf('perform')<changed.lastIndexOf('begin'));
 console.log('CONFIRMED: first-token regex can insert before executable BEGIN when a comment contains BEGIN; live fingerprint gate required.');
} finally { await cluster.stop(); }
