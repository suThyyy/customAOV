import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { bootstrap,as,ids,migration,startLocalPostgres,version,roomFixture,startGame,report } from './helpers/huy31-local-postgres.mjs';
const cluster=await startLocalPostgres(process.argv[2]??'../customaov-platform'),db=cluster.db;
let checks=0;
const eq=(a,b)=>{assert.deepEqual(a,b);checks++;};
const denied=async(c,q,args,pattern)=>{await assert.rejects(c.query(q,args),pattern);checks++;};
const correction='select public.admin_correct_game_match_id($1,$2,$3,$4,$5) value';
const reason='Independently verified case evidence';
const cmd=async(name,room,extra=[])=> (await db.query(`select public.${name}($1,$2,$3${extra.map((_,i)=>`,$${i+4}`).join('')}) value`,[room,await version(db,room),randomUUID(),...extra])).rows[0].value;
async function game(room){
 await cmd('prepare_game_v2',room);
 const players=(await db.query('select * from public.room_current_players where room_id=$1 order by slot',[room])).rows;
 const prep=players[0].preparation_id;
 await cmd('save_preparation_lineup_v2',room,[prep,JSON.stringify(players.map((p,i)=>({member_id:p.member_id,team:i<5?'a':'b',skill_mode:'random'})))]);
 return (await cmd('start_game_v2',room,[prep])).game_id;
}
async function create(bo=null){
 const room=(await db.query("select public.create_room_v2($1,'Correction fixture',$2,$3) value",[randomUUID(),bo?'COMPETITIVE':'NORMAL',bo])).rows[0].value.room_id;
 for(let i=0;i<10;i++)await cmd('add_room_player_v2',room,['Player '+i]);return room;
}
const confirm=(r,g)=>cmd('confirm_game_result_v2',r,[g,'match-'+g,'a',true]);
const frozen=async()=> (await db.query(`select jsonb_build_object(
 'rooms',(select jsonb_agg(to_jsonb(r) order by id) from public.rooms r),
 'series',(select jsonb_agg(to_jsonb(s) order by id) from public.room_series s),
 'games',(select jsonb_agg(to_jsonb(g)-'match_id' order by id) from public.series_games g),
 'rosters',(select jsonb_agg(to_jsonb(p) order by game_id,slot) from public.game_players p),
 'members',(select jsonb_agg(to_jsonb(m) order by id) from public.room_members m),
 'queue',(select jsonb_agg(to_jsonb(q) order by id) from public.room_queue_entries q),
 'preparations',(select jsonb_agg(to_jsonb(p) order by id) from public.room_game_preparations p),
 'revisions',(select jsonb_agg(to_jsonb(v) order by id) from public.game_result_revisions v),
 'gates',(select to_jsonb(x) from public.room_modes_release x)) value`)).rows[0].value;
try{
 await bootstrap(db);await as(db,null,'postgres');
 for(const suffix of ['01_game_roster_foundation','02_room_modes_v2_schema','03_room_commands_security','04_room_preparation_queue','05_games_results_assignments','06_normal_match_rotation','07_room_reads_legacy_compat','08_room_modes_activation'])await db.query(migration('20261130_'+suffix));
 await db.query(readFileSync(new URL('../db/verification/admin_correction_preflight.sql',import.meta.url),'utf8'));
 await db.query(migration('20261201_09_admin_result_correction'));
 const targets=[];
 for(const bo of [1,3,5,7]){
  await as(db,ids.owner);const room=await create(bo);const g=await game(room);await confirm(room,g);
  if(bo>1){const later=await game(room);await confirm(room,later);} // Earlier Game remains eligible.
  if(bo===1){await cmd('prepare_game_v2',room);} // A later Series preparation exists.
  targets.push({room,g});
 }
 for(const rotation of ['keep','refresh']){
  await as(db,ids.owner);const room=await create(),g=await game(room);await confirm(room,g);
  if(rotation==='refresh')for(let i=0;i<10;i++)await cmd('add_room_player_v2',room,['Next '+i]);
  await cmd('rotate_normal_match_v2',room,[g,rotation]);
  // Already preparing: balance/start directly, then complete and close later Series.
  const players=(await db.query('select * from public.room_current_players where room_id=$1 order by slot',[room])).rows;
  await cmd('save_preparation_lineup_v2',room,[players[0].preparation_id,JSON.stringify(players.map((p,i)=>({member_id:p.member_id,team:i<5?'a':'b',skill_mode:'random'})))]);
  const next=(await cmd('start_game_v2',room,[players[0].preparation_id])).game_id;await confirm(room,next);await cmd('close_room_v2',room);
  targets.push({room,g});
 }
 // Verified legacy contract, including original result revisions and later Game.
 await as(db,ids.owner);const lr=await roomFixture(db,3,10),lg=await startGame(db,lr.id);
 await report(db,lr.id,lg.id,'legacy-original');const lg2=await startGame(db,lr.id);await report(db,lr.id,lg2.id,'legacy-later');
 targets.push({room:lr.id,g:lg.id,old:'legacy-original'});
 await as(db,null,'postgres');
 await db.query('update public.room_modes_release set create_enabled=false,operate_enabled=false');
 for(const {g,room,old='match-'+g} of targets){
  const args=['case-'+g,g,old,'fixed-'+g,reason],before=await frozen();
  for(const role of ['anon','authenticated','service_role']){await as(db,ids.owner,role);await denied(db,correction,args,/permission denied/);}
  await as(db,null,'postgres');
  await denied(db,"update public.series_games set match_id='bypass' where id=$1",[g],/IMMUTABLE/);
  await denied(db,"update public.series_games set winner='b' where id=$1",[g],/IMMUTABLE/);
  await denied(db,correction,[args[0],g,'stale',args[3],reason],/STALE/);
  await denied(db,correction,[args[0],g,old,'',reason],/Invalid/);
  await db.query(correction,args);eq(await frozen(),before);
  eq((await db.query(correction,args)).rows[0].value.replayed,true);
  await denied(db,correction,[args[0],g,old,'different',reason],/CASE_ID_CONFLICT/);
  await db.query(correction,['again-'+g,g,args[3],'again-'+g,reason]);
  await denied(db,"update public.series_games set match_id='bypass' where id=$1",[g],/IMMUTABLE/);
  await as(db,ids.owner);
  eq((await db.query('select public.read_game_detail_v2($1) value',[g])).rows[0].value.game.match_id,'again-'+g);
  const history=(await db.query('select public.read_room_history_v2($1,50) value',[room])).rows[0].value;
  eq(history.find(x=>x.id===g).match_id,'again-'+g);
  await as(db,null,'postgres');
 }
 // Gates entirely OFF: immutable results still protected and correction works.
 await db.query('update public.room_modes_release set results_locked=false');
 const g=targets[0].g,args=['race-case',g,'again-'+g,'race-new',reason];
 await denied(db,"update public.series_games set winner='b' where id=$1",[g],/IMMUTABLE/);
 const b=await cluster.connect();await db.query('begin');await db.query(correction,args);
 await db.query('savepoint one_use');
 await denied(db,"update public.series_games set match_id='second-update' where id=$1",[g],/IMMUTABLE/);
 await db.query('rollback to savepoint one_use');
 const replay=b.query(correction,args);await db.query('commit');eq((await replay).rows[0].value.replayed,true);
 await denied(db,correction,['collision',g,'race-new','again-'+targets[1].g,reason],/duplicate key/);
 eq((await db.query("select count(*)::int n from public.admin_game_corrections where case_id='collision'")).rows[0].n,0);
 await db.query('begin');await db.query(correction,['rollback',g,'race-new','rollback-id',reason]);await db.query('rollback');
 eq((await db.query('select match_id from public.series_games where id=$1',[g])).rows[0].match_id,'race-new');
 // Competing distinct cases use Game row lock; stale loser cannot overwrite.
 await db.query('begin');await db.query(correction,['winner-case',g,'race-new','race-final',reason]);
 const loser=b.query(correction,['loser-case',g,'race-new','race-loser',reason]).then(()=>null,e=>e);
 await db.query('commit');assert.match((await loser).message,/STALE/);checks++;
 await as(db,ids.owner);
 await denied(db,'select public.report_series_result($1,$2,$3,$4,$5,true,true)',[lr.id,await version(db,lr.id),lg.id,'forged','b'],/IMMUTABLE/);
 await as(db,null,'postgres');
 // Legacy record without original confirmation evidence is unsupported.
 await db.query('begin');await db.query('delete from public.game_result_revisions where game_id=$1',[lg.id]);
 await db.query('savepoint evidence');
 await denied(db,correction,['no-evidence',lg.id,'again-'+lg.id,'unsupported',reason],/Unsupported legacy/);
 await db.query('rollback');
 await db.query(readFileSync(new URL('../db/verification/admin_correction_postflight.sql',import.meta.url),'utf8'));
 console.log(`PASS ${checks} Match-ID-only correction assertions, disposable native PostgreSQL.`);
}finally{await cluster.stop();}
