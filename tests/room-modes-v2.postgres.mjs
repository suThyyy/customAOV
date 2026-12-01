import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as, version, roomFixture, startGame, report as legacyReport } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres(process.argv[2] ?? '../customaov-platform');
const db = cluster.db;
let checks = 0;
const eq = (a, b, message) => { assert.deepEqual(a, b, message); checks++; };
const reject = async (work, pattern) => { await assert.rejects(work, pattern); checks++; };
const rpc = async (client, name, args) => {
 const entries = Object.entries(args);
 if (!/^[a-z_0-9]+$/.test(name) || entries.some(([key]) => !/^p_[a-z_]+$/.test(key))) throw Error('Unsafe fixture identifier');
 return (await client.query(`select public.${name}(${entries.map(([key], i) => `${key}=>$${i+1}`).join(',')}) value`, entries.map(([, value]) => value && typeof value==='object' ? JSON.stringify(value) : value))).rows[0].value;
};
const command = async (name, room, extra = {}, client = db, commandId = randomUUID()) => rpc(client, name, {
 p_room_id: room, p_version: await version(client, room), p_command_id: commandId, ...extra,
});
const state = room => rpc(db, 'read_room_state_v2', { p_room_id: room });
const create = async (mode = 'NORMAL', bo = null, count = 12, host = false) => {
 const result = await rpc(db, 'create_room_v2', { p_command_id: randomUUID(), p_name: 'Local fixture', p_room_mode: mode, p_best_of: bo });
 for (let i = 0; i < count; i++) await command('add_room_player_v2', result.room_id, { p_display_name: `P${i}` });
 if (host) {
  const s = await state(result.room_id);
  await rpc(db, 'join_open_room', { p_invite_code: s.room.invite_code, p_display_name: 'Host' });
 }
 return result.room_id;
};
const prepare = room => command('prepare_game_v2', room);
const balance = async room => {
 const s = await state(room);
 return command('save_preparation_lineup_v2', room, { p_preparation_id: s.preparation.id,
  p_players: s.currentPlayers.map((p,i) => ({ member_id: p.member_id, team: i<5?'a':'b', skill_mode: 'random', skill_value: null, skill_score: null })) });
};
const start = async room => command('start_game_v2', room, { p_preparation_id: (await state(room)).preparation.id });
const confirm = (room, game, winner = 'a', id = randomUUID()) => command('confirm_game_result_v2', room, {
 p_game_id: game, p_match_id: `local-${id}`, p_winner: winner, p_confirm: true,
});
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation','20261130_02_room_modes_v2_schema','20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue','20261130_05_games_results_assignments','20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat','20261130_08_room_modes_activation']) await db.query(migration(name));
 await as(db, ids.owner);
 // Legacy fixed-Series clients must still finish BO3/5/7 after all v2 migrations.
 for(const bo of [3,5,7]) {
  const legacy=await roomFixture(db,bo,10);
  let last;
  for(let i=0;i<Math.floor(bo/2)+1;i++) {
   last=await startGame(db,legacy.id);
   const saved=await rpc(db,'read_game_roster',{p_game_id:last.id});
   eq(saved.source_version,1);eq(saved.players.length,10);
   await legacyReport(db,legacy.id,last.id,`legacy-v2-regression-${bo}-${i}`);
  }
  eq((await state(legacy.id)).series.complete,true);
  await reject(legacyReport(db,legacy.id,last.id,'legacy-correction','b',true),/RESULT_FINALIZED/);
 }
 for (const bo of [1,3,5,7]) {
  const room = await create('COMPETITIVE', bo);
  const frozen = [];
  for (let i=0;i<Math.floor(bo/2)+1;i++) {
   await prepare(room); await balance(room);
   const started = await start(room);
   frozen.push(await rpc(db,'read_game_roster',{p_game_id:started.game_id}));
   eq(frozen.at(-1).players.length,10);
   eq(frozen.at(-1).source_version,2);
   await reject(command('swap_preparation_players_v2',room,{p_preparation_id:randomUUID(),p_first:randomUUID(),p_second:randomUUID()}),/INVALID_PREPARATION/);
   await command('assign_game_v2',room,{p_game_id:started.game_id,p_mode:'automatic'});
   eq((await state(room)).games.at(-1).assignments.length,10);
   await confirm(room,started.game_id);
   await reject(command('assign_game_v2',room,{p_game_id:started.game_id,p_mode:'manual',p_players:[]}),/FINALIZED/);
   await reject(confirm(room,started.game_id,'b'),/FINALIZED/);
   for (const old of frozen) eq(await rpc(db,'read_game_roster',{p_game_id:old.game_id}),old,'Earlier Game roster immutable');
  }
  eq((await state(room)).series.complete,true);
  eq((await state(room)).series.blue_wins,Math.floor(bo/2)+1);
 }
 for (const waitingCount of [0,7,10,20]) {
  const room = await create('NORMAL',null,9,true);
  await prepare(room); await balance(room);
  const g = await start(room);
  const frozen = await rpc(db,'read_game_detail_v2',{p_game_id:g.game_id});
  for(let i=0;i<waitingCount;i++) await command('add_room_player_v2',room,{p_display_name:`W${i}`});
  await confirm(room,g.game_id);
  const before = await state(room);
  const args = {p_room_id:room,p_version:before.version,p_command_id:randomUUID(),p_completed_game_id:g.game_id,p_action:'refresh'};
  const rotated = await rpc(db,'rotate_normal_match_v2',args);
  eq((await rpc(db,'rotate_normal_match_v2',args)).replayed,true);
  const after = await state(room);
  eq(after.currentPlayers.length,Math.min(10,waitingCount));
  eq(after.members.filter(m=>m.status==='active').length,waitingCount);
  eq(after.room.host_user_id,ids.owner);
  eq((await rpc(db,'read_game_detail_v2',{p_game_id:g.game_id})).roster,frozen.roster);
  await reject(rpc(db,'rotate_normal_match_v2',{...args,p_action:'keep'}),/PAYLOAD_MISMATCH/);
  eq(after.preparation.id,rotated.preparation_id);
 }
 const room = await create('NORMAL',null,50);
 await prepare(room); await balance(room);
 let s = await state(room);
 const old = s.currentPlayers[0];
 const waiting = s.queue.filter(q=>q.status==='waiting');
 await command('swap_preparation_players_v2',room,{p_preparation_id:s.preparation.id,p_first:old.member_id,p_second:waiting[1].member_id});
 s = await state(room);
 eq(s.queue.length,50);
 eq(s.queue.filter(q=>q.status==='waiting').map(q=>q.member_id),[...waiting.filter((_,i)=>i!==1).map(q=>q.member_id),old.member_id]);
 eq(s.currentPlayers[0].member_id,waiting[1].member_id);
 await command('kick_room_member_v2',room,{p_member_id:s.currentPlayers[2].member_id});
 s = await state(room); eq(s.currentPlayers.length,9,'Kick never fills');
 await reject(start(room),/complete active 5v5/);
 await command('fill_preparation_slot_v2',room,{p_preparation_id:s.preparation.id,p_slot:3,p_member_id:s.queue.find(q=>q.status==='waiting').member_id});
 await balance(room);
 const g = await start(room);
 const reportArgs = {p_room_id:room,p_version:await version(db,room),p_command_id:randomUUID(),p_game_id:g.game_id,p_match_id:'local-retry',p_winner:'a',p_confirm:true};
 await rpc(db,'confirm_game_result_v2',reportArgs);
 eq((await rpc(db,'confirm_game_result_v2',reportArgs)).replayed,true);
 eq((await state(room)).series.blue_wins,1);
 await command('rotate_normal_match_v2',room,{p_completed_game_id:g.game_id,p_action:'keep'});
 eq((await state(room)).currentPlayers.length,10);
 await reject(rpc(db,'prepare_next_open_room_round',{p_room_id:room}),/v2 lifecycle/);
 for (const actor of [ids.user,ids.other,ids.super]) {
  await as(db,actor);
  await reject(rpc(db,'read_room_state_v2',{p_room_id:room}),/access denied/);
  await reject(rpc(db,'prepare_game_v2',{p_room_id:room,p_version:0,p_command_id:randomUUID()}),/organizer|owner/i);
 }
 await as(db,ids.owner);
 const race = await create('COMPETITIVE',3);
 await prepare(race); await balance(race);
 const beforeRace = await state(race);
 const b = await cluster.connect(); await as(b,ids.owner);
 await db.query('begin');
 const aResult = await rpc(db,'start_game_v2',{p_room_id:race,p_version:beforeRace.version,p_command_id:randomUUID(),p_preparation_id:beforeRace.preparation.id});
 const lost = rpc(b,'start_game_v2',{p_room_id:race,p_version:beforeRace.version,p_command_id:randomUUID(),p_preparation_id:beforeRace.preparation.id}).then(value=>({value}),error=>({error}));
 await db.query('commit'); eq((await lost).error?.code,'40001');
 eq((await state(race)).games.length,1);
 eq((await rpc(db,'read_game_roster',{p_game_id:aResult.game_id})).players.length,10);
 // Explicit two-connection races, using the same observed version, never sleeps.
 const raceCommands=async(room,first,second)=>{
  const v=await version(db,room);
  await db.query('begin');
  await rpc(db,first.name,{p_room_id:room,p_version:v,p_command_id:randomUUID(),...first.args});
  const result=rpc(b,second.name,{p_room_id:room,p_version:v,p_command_id:randomUUID(),...second.args}).then(value=>({value}),error=>({error}));
  await db.query('commit');eq((await result).error?.code,'40001');
 };
 for(const operation of ['swap','kick']) {
  const r=await create('COMPETITIVE',3);await prepare(r);await balance(r);const before=await state(r);
  await raceCommands(r,operation==='swap'?{name:'swap_preparation_players_v2',args:{p_preparation_id:before.preparation.id,p_first:before.currentPlayers[0].member_id,p_second:before.currentPlayers[5].member_id}}
   :{name:'kick_room_member_v2',args:{p_member_id:before.currentPlayers[0].member_id}},
   {name:'start_game_v2',args:{p_preparation_id:before.preparation.id}});
  eq((await state(r)).games.length,0);
 }
 const leaveRace=await create('NORMAL',null,9,true);await prepare(leaveRace);await balance(leaveRace);
 const leaveBefore=await state(leaveRace);await db.query('begin');await rpc(db,'leave_open_room',{p_room_id:leaveRace});
 const blockedStart=rpc(b,'start_game_v2',{p_room_id:leaveRace,p_version:leaveBefore.version,p_command_id:randomUUID(),p_preparation_id:leaveBefore.preparation.id}).then(value=>({value}),error=>({error}));
 await db.query('commit');eq((await blockedStart).error?.code,'40001');eq((await state(leaveRace)).currentPlayers.length,9);
 const finalRace=await create();await prepare(finalRace);await balance(finalRace);const fg=await start(finalRace);
 const report={p_game_id:fg.game_id,p_match_id:'confirm-race',p_winner:'a',p_confirm:true};
 await raceCommands(finalRace,{name:'confirm_game_result_v2',args:report},{name:'confirm_game_result_v2',args:{...report,p_match_id:'confirm-loser',p_winner:'b'}});
 eq((await state(finalRace)).series.blue_wins,1);eq((await rpc(db,'read_game_detail_v2',{p_game_id:fg.game_id})).revisions.length,1);
 await raceCommands(finalRace,{name:'rotate_normal_match_v2',args:{p_completed_game_id:fg.game_id,p_action:'refresh'}},{name:'rotate_normal_match_v2',args:{p_completed_game_id:fg.game_id,p_action:'keep'}});
 eq((await state(finalRace)).members.filter(m=>m.status==='active').length,2);
 for(const mode of ['tier','rank']) {
  const created=await rpc(db,'create_room_v2',{p_command_id:randomUUID(),p_name:'Skill fixture',p_room_mode:'COMPETITIVE',p_best_of:1,p_mode:mode});
  for(let i=0;i<10;i++)await command('add_room_player_v2',created.room_id,{p_display_name:`Skill${i}`});
  await prepare(created.room_id);const prep=await state(created.room_id);
  await reject(start(created.room_id),/complete active 5v5/);
  await command('save_preparation_lineup_v2',created.room_id,{p_preparation_id:prep.preparation.id,p_players:prep.currentPlayers.map((p,i)=>({member_id:p.member_id,team:i<5?'a':'b',skill_mode:mode,skill_value:String(i+1),skill_score:i+1}))});
  const sg=await start(created.room_id);eq((await rpc(db,'read_game_roster',{p_game_id:sg.game_id})).players.every(p=>p.skill_mode===mode),true);
 }
 const fillRace=await create();await prepare(fillRace);let fillState=await state(fillRace);
 await command('kick_room_member_v2',fillRace,{p_member_id:fillState.currentPlayers[0].member_id});fillState=await state(fillRace);
 const fillers=fillState.queue.filter(q=>q.status==='waiting');
 await raceCommands(fillRace,{name:'fill_preparation_slot_v2',args:{p_preparation_id:fillState.preparation.id,p_slot:1,p_member_id:fillers[0].member_id}},
  {name:'fill_preparation_slot_v2',args:{p_preparation_id:fillState.preparation.id,p_slot:1,p_member_id:fillers[1].member_id}});
 eq((await state(fillRace)).currentPlayers.length,10);
 const startWins=await create('COMPETITIVE',3);await prepare(startWins);await balance(startWins);const sw=await state(startWins);
 await raceCommands(startWins,{name:'start_game_v2',args:{p_preparation_id:sw.preparation.id}},
  {name:'swap_preparation_players_v2',args:{p_preparation_id:sw.preparation.id,p_first:sw.currentPlayers[0].member_id,p_second:sw.currentPlayers[5].member_id}});
 const swGame=(await state(startWins)).games[0];eq((await rpc(db,'read_game_roster',{p_game_id:swGame.id})).players.length,10);
 await raceCommands(startWins,{name:'confirm_game_result_v2',args:{p_game_id:swGame.id,p_match_id:'confirm-before-prepare',p_winner:'a',p_confirm:true}},
  {name:'prepare_game_v2',args:{}});
 eq((await state(startWins)).preparation,null);eq((await state(startWins)).room.phase_v2,'BETWEEN_GAMES');
 const rotateClose=await create();await prepare(rotateClose);await balance(rotateClose);const rc=await start(rotateClose);await confirm(rotateClose,rc.game_id);
 await raceCommands(rotateClose,{name:'rotate_normal_match_v2',args:{p_completed_game_id:rc.game_id,p_action:'refresh'}},{name:'close_room_v2',args:{}});
 eq((await state(rotateClose)).room.status,'open');
 const rotateJoin=await create('NORMAL',null,11);await prepare(rotateJoin);await balance(rotateJoin);const rj=await start(rotateJoin);await confirm(rotateJoin,rj.game_id);
 const rjBefore=await state(rotateJoin);await db.query('begin');
 await rpc(db,'rotate_normal_match_v2',{p_room_id:rotateJoin,p_version:rjBefore.version,p_command_id:randomUUID(),p_completed_game_id:rj.game_id,p_action:'refresh'});
 const joinAfter=rpc(b,'join_open_room',{p_invite_code:rjBefore.room.invite_code,p_display_name:'Late Host'});await db.query('commit');await joinAfter;
 eq((await state(rotateJoin)).currentPlayers.length,1);eq((await state(rotateJoin)).queue.filter(q=>q.status==='waiting').length,1);
 const startLeave=await create('NORMAL',null,9,true);await prepare(startLeave);await balance(startLeave);const sl=await state(startLeave);await db.query('begin');
 const slStarted=await rpc(db,'start_game_v2',{p_room_id:startLeave,p_version:sl.version,p_command_id:randomUUID(),p_preparation_id:sl.preparation.id});
 const leaveAfter=rpc(b,'leave_open_room',{p_room_id:startLeave});await db.query('commit');await leaveAfter;
 eq((await rpc(db,'read_game_roster',{p_game_id:slStarted.game_id})).players.length,10);eq((await state(startLeave)).members.filter(m=>m.status==='active').length,9);
 await as(db,ids.super);const superRoom=await create('COMPETITIVE',1,10);await prepare(superRoom);await balance(superRoom);const superGame=await start(superRoom);
 await confirm(superRoom,superGame.game_id);eq((await state(superRoom)).series.complete,true);
 await as(db,null,'postgres');await db.query("select public.assign_platform_role($1,'user','local fixture','revocation test')",[ids.owner]);
 await as(db,ids.owner);await reject(rpc(db,'confirm_game_result_v2',reportArgs),/organizer|role/i);
 await as(db,null,'postgres');await db.query("select public.assign_platform_role($1,'admin','local fixture','restore fixture role')",[ids.owner]);
 await as(db,ids.owner,'authenticated',true);await reject(rpc(db,'read_room_state_v2',{p_room_id:race}),/access denied|permanent/i);
 await as(db,ids.owner);
 await reject(db.query('select public.room_v2_prepare($1,false)',[race]),/permission denied/);
 await reject(db.query('update public.game_players set display_name=\'tamper\' where game_id=$1',[aResult.game_id]),/permission denied/);
 await reject(db.query('update public.room_modes_release set operate_enabled=false'),/permission denied/);
 await as(db,null,'anon');await reject(rpc(db,'read_room_state_v2',{p_room_id:race}),/permission denied/);
 await as(db,null,'service_role');await reject(rpc(db,'prepare_game_v2',{p_room_id:race,p_version:0,p_command_id:randomUUID()}),/permission denied/);
 await as(db,null,'postgres');
 await reject(db.query('update public.series_games set match_id=\'tamper\' where id=$1',[fg.game_id]),/IMMUTABLE/);
 await reject(db.query('delete from public.game_players where game_id=$1',[fg.game_id]),/sealed|immutable/i);
 await db.query('update public.room_modes_release set create_enabled=false,operate_enabled=false');
 await reject(db.query('update public.series_games set match_id=\'rollback-tamper\' where id=$1',[fg.game_id]),/IMMUTABLE/);
 await as(db,ids.owner);eq((await rpc(db,'read_room_capabilities',{p_room_id:finalRace})).immutable_results_enabled,true);
 await as(db,null,'postgres');
 const audit=await db.query(readFileSync(new URL('../db/verification/room_modes_v2_postflight.sql',import.meta.url),'utf8'));
 eq(audit[0].rows.every(r=>r.relrowsecurity&&r.client_writes_denied&&r.guest_denied),true);
 eq(audit[1].rows.every(r=>r.sealed&&r.roster_valid),true);
 eq(audit[2].rows.every(r=>r.score_valid),true);
 eq(audit[3].rows.length,0);eq(audit[4].rows[0].results_locked,true);
 console.log(`PASS: ${checks} v2 assertions (all eight migrations, BO1/3/5/7, rotation, FIFO50, roles, immutable confirm and native race).`);
} finally { await cluster.stop(); }
