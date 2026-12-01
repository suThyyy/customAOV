// Metadata-only export replay on fresh loopback PostgreSQL. Never connects to Production.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { bootstrap,as,migration,startLocalPostgres } from './helpers/huy31-local-postgres.mjs';
const file=process.env.ROOM_MODES_LIVE_AUDIT;
if(!file) throw new Error('ROOM_MODES_LIVE_AUDIT must point to privately collected metadata JSON');
const live=JSON.parse(readFileSync(file,'utf8'));
assert.equal(live.project,'mbgiwrocfacxianindfp');
const roles=migration('20261123_02_room_role_authorization');
const expected=[...roles.matchAll(/\('([^']+)','([a-f0-9]{32})',\d+\)/g)];
assert.equal(expected.length,17);
const md5=s=>createHash('md5').update(s,'utf8').digest('hex');
for(const [,signature,hash] of expected){
 const f=live.functions.find(x=>x.signature===signature); assert.ok(f,signature);
 assert.equal(md5(f.prosrc),f.source_md5);
 const guard=`\n perform public.require_room_organizer(${signature.startsWith('create_')?'null::uuid':'p_room_id'});`;
 assert.equal(f.prosrc.split(guard).length,2,signature+' exactly one inserted role guard');
 assert.equal(md5(f.prosrc.replace(guard,'')),hash,signature+' exact historical preimage verified');
}
console.log('PASS: all17 current live RPC bodies reverse exactly to historical migration02 fingerprints; no guessed original export.');
const cluster=await startLocalPostgres(process.argv[2]??'../customaov-platform');
try {
 await bootstrap(cluster.db); await as(cluster.db,null,'postgres');
 const localColumns=(await cluster.db.query(`select c.relname "table",a.attname "column",format_type(a.atttypid,a.atttypmod) type,a.attnotnull as "notnull"
 from pg_attribute a join pg_class c on c.oid=a.attrelid where c.relnamespace='public'::regnamespace and a.attnum>0 and not a.attisdropped`)).rows;
 const scope=['rooms','room_members','room_queue_entries','room_current_players','room_series','series_players','series_games','game_result_revisions'];
 let cols=0;
 for(const c of live.inventory.columns.filter(c=>scope.includes(c.table))){
  const local=localColumns.find(l=>l.table===c.table&&l.column===c.column);
  assert.ok(local,`${c.table}.${c.column}`);assert.equal(local.type,c.type);assert.equal(local.notnull,c.notnull);cols++;
 }
 assert.equal(localColumns.filter(c=>scope.includes(c.table)).length,cols);
 console.log(`PASS: ${cols} live Room-domain columns match local names/types/nullability with no extra DTO fields.`);
 const norm=s=>s.replace(/\r\n/g,'\n').trim();
 let same=0;
 for(const f of live.functions){
  const p=(await cluster.db.query('select prosrc from pg_proc where oid=to_regprocedure($1)',[f.signature])).rows[0];
  if(p && norm(p.prosrc)===norm(f.prosrc))same++;
  else console.log('NORMALIZED DRIFT',f.signature);
 }
 console.log(`Normalized local/live function match ${same}/${live.functions.length}`);
 for(const [,signature] of expected){
  const f=live.functions.find(x=>x.signature===signature);
  await cluster.db.query(f.definition);
  await cluster.db.query(`grant execute on function public.${signature} to service_role`);
 }
 // Reproduce the observed postgres/public Supabase defaults before new objects.
 await cluster.db.query(`alter default privileges in schema public grant all on tables to anon,authenticated,service_role;
 alter default privileges in schema public grant all on sequences to anon,authenticated,service_role;
 alter default privileges in schema public grant execute on functions to anon,authenticated,service_role;`);
 for(const suffix of ['01_game_roster_foundation','02_room_modes_v2_schema','03_room_commands_security','04_room_preparation_queue','05_games_results_assignments','06_normal_match_rotation'])await cluster.db.query(migration('20261130_'+suffix));
 const before=(await cluster.db.query("select oid,prosrc,to_jsonb(p)-'prosrc' metadata from pg_proc p where pronamespace='public'::regnamespace")).rows;
 await cluster.db.query(migration('20261130_07_room_reads_legacy_compat'));
 let compared=0;
 for(const [,signature] of expected.filter(x=>!x[1].startsWith('create_'))){
  const after=(await cluster.db.query("select oid,prosrc,to_jsonb(p)-'prosrc' metadata from pg_proc p where oid=to_regprocedure($1)",[signature])).rows[0];
  const prev=before.find(x=>x.oid===after.oid);
  assert.deepEqual(after.metadata,prev.metadata);
  assert.equal(after.prosrc.replace('\n perform public.room_modes_require_legacy(p_room_id);','').replace("\n if p_correct and (select results_locked from public.room_modes_release) then raise exception 'RESULT_FINALIZED'; end if;",''),prev.prosrc);
  compared++;
 }
 console.log(`PASS: ${compared} exact live definitions rewritten locally, OID/ACL/owner/config and remaining body unchanged.`);
 const exposed=(await cluster.db.query(`select p.oid::regprocedure::text signature from pg_proc p
 where pronamespace='public'::regnamespace and p.proname in
 ('room_v2_lock','room_v2_receipt','room_v2_finish','room_v2_prepare','room_v2_queue_command','room_modes_require_legacy','capture_legacy_game_roster')
 and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE') or has_function_privilege('service_role',p.oid,'EXECUTE'))`)).rows;
 assert.deepEqual(exposed,[]);
 console.log('PASS: new private helpers remain inaccessible under observed Supabase default privileges.');
} finally {await cluster.stop();}
