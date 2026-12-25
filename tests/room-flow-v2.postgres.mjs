import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as, version } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const eq = (a, b, message) => { assert.deepEqual(a, b, message); checks++; };
const reject = async (work, pattern) => { await assert.rejects(work, pattern); checks++; };
const rpc = async (name, args) => {
 const entries = Object.entries(args);
 if (!/^[a-z_0-9]+$/.test(name) || entries.some(([key]) => !/^p_[a-z_]+$/.test(key))) throw Error('Unsafe fixture identifier');
 return (await db.query(`select public.${name}(${entries.map(([key], i) => `${key}=>$${i+1}`).join(',')}) value`,
  entries.map(([, value]) => value && typeof value === 'object' ? JSON.stringify(value) : value))).rows[0].value;
};
const command = async (name, room, extra = {}, commandId = randomUUID()) => rpc(name, {
 p_room_id: room, p_version: await version(db, room), p_command_id: commandId, ...extra,
});
const state = room => rpc('read_room_state_v2', { p_room_id: room });
const create = async (mode = 'NORMAL', bo = null, count = 9) => {
 const result = await rpc('create_room_v2', { p_command_id: randomUUID(), p_name: 'Flow fixture', p_room_mode: mode, p_best_of: bo });
 for (let i = 0; i < count; i++) await command('add_room_player_v2', result.room_id, { p_display_name: `P${i}` });
 return result.room_id;
};
const prepare = room => command('prepare_game_v2', room);
const balance = async room => {
 const s = await state(room);
 return command('save_preparation_lineup_v2', room, { p_preparation_id: s.preparation.id,
  p_players: s.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' })) });
};
const start = async room => command('start_game_v2', room, { p_preparation_id: (await state(room)).preparation.id });
const play = async room => { await prepare(room); await balance(room); return (await start(room)).game_id; };
const confirm = (room, game, winner = 'a', match = `local-${randomUUID()}`) =>
 command('confirm_game_result_v2', room, { p_game_id: game, p_match_id: match, p_winner: winner, p_confirm: true });
const teams = s => s.currentPlayers.map(p => [p.member_id, p.slot, p.team]);
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 // Production order: 01–07 → 09 → 08, then this migration.
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2']) await db.query(migration(name));
 await as(db, ids.owner);

 // L: the Host is the first member and first in the queue; create replays.
 const createId = randomUUID();
 const created = await rpc('create_room_v2', { p_command_id: createId, p_name: 'Host plays', p_room_mode: 'NORMAL', p_best_of: null });
 eq((await rpc('create_room_v2', { p_command_id: createId, p_name: 'Host plays', p_room_mode: 'NORMAL', p_best_of: null })).replayed, true);
 let s = await state(created.room_id);
 eq(s.members.length, 1);
 eq(s.members[0].user_id, ids.owner);
 eq(s.queue.map(q => q.member_id), [s.members[0].id]);

 // E: visibility changes with version, replay and payload checks.
 const room = await create('NORMAL', null, 11);
 eq((await state(room)).room.visibility, 'private');
 const visId = randomUUID(), v0 = await version(db, room);
 await rpc('set_room_visibility_v2', { p_room_id: room, p_version: v0, p_command_id: visId, p_visibility: 'public' });
 eq((await state(room)).room.visibility, 'public');
 eq((await rpc('set_room_visibility_v2', { p_room_id: room, p_version: v0, p_command_id: visId, p_visibility: 'public' })).replayed, true);
 await reject(rpc('set_room_visibility_v2', { p_room_id: room, p_version: v0, p_command_id: visId, p_visibility: 'private' }), /PAYLOAD_MISMATCH/);
 await reject(rpc('set_room_visibility_v2', { p_room_id: room, p_version: v0, p_command_id: randomUUID(), p_visibility: 'private' }), e => e.code === '40001');
 await reject(command('set_room_visibility_v2', room, { p_visibility: 'secret' }), /Invalid visibility/);

 // J/H: requeue before start fills the slot from the queue and sends the member to the back.
 await prepare(room);
 s = await state(room);
 const moved = s.currentPlayers[2], firstWaiting = s.queue.find(q => q.status === 'waiting');
 await command('requeue_room_member_v2', room, { p_member_id: moved.member_id });
 s = await state(room);
 eq(s.currentPlayers.length, 10);
 eq(s.currentPlayers.find(p => p.slot === moved.slot).member_id, firstWaiting.member_id);
 eq(s.queue.at(-1).member_id, moved.member_id);
 eq(s.queue.at(-1).status, 'waiting');
 eq(s.queue.length, 12, 'Requeue never drops anyone');

 // F: Match ID is optional and stored as NULL; two Games without ID do not collide.
 await balance(room);
 const g1 = (await start(room)).game_id;
 await reject(command('requeue_room_member_v2', room, { p_member_id: moved.member_id }), /INVALID_PHASE/);
 await confirm(room, g1, 'a', '   ');
 let detail = await rpc('read_game_detail_v2', { p_game_id: g1 });
 eq(detail.game.match_id, null);
 eq(detail.revisions.map(r => r.match_id), [null]);
 await reject(confirm(room, g1, 'b', ''), /FINALIZED/);

 // H: requeue rotation puts the waiting players first, then the ten who played.
 s = await state(room);
 const waitingBefore = s.queue.filter(q => q.status === 'waiting').map(q => q.member_id);
 const playedSlots = (await rpc('read_game_roster', { p_game_id: g1 })).players.sort((a, b) => a.slot - b.slot).map(p => p.member_id);
 const rotateArgs = { p_room_id: room, p_version: s.version, p_command_id: randomUUID(), p_completed_game_id: g1, p_action: 'requeue' };
 await rpc('rotate_normal_match_v2', rotateArgs);
 eq((await rpc('rotate_normal_match_v2', rotateArgs)).replayed, true);
 s = await state(room);
 eq(s.currentPlayers.map(p => p.member_id), [...waitingBefore, ...playedSlots].slice(0, 10));
 eq(s.members.filter(m => m.status === 'active').length, 12);
 eq(s.preparation.rotation, 'requeue');
 await reject(command('rotate_normal_match_v2', room, { p_completed_game_id: g1, p_action: 'shuffle' }), /INVALID_PHASE_OR_ROTATION/);
 await balance(room);
 eq(s.preparation.series_id, null, 'Rotation starts a new Series');
 await reject(command('requeue_room_member_v2', room, { p_member_id: randomUUID() }), /Active membership required/);

 // K: invite preview without joining; then lobby code visible only to Host and the ten players.
 const lobby = await rpc('create_room_v2', { p_command_id: randomUUID(), p_name: 'Lobby fixture', p_room_mode: 'COMPETITIVE', p_best_of: 3 });
 const invite = (await state(lobby.room_id)).room.invite_code;
 await as(db, ids.user);
 let preview = await rpc('read_room_invite_preview_v2', { p_invite_code: invite });
 eq([preview.room_name, preview.room_mode, preview.best_of, preview.active_members, preview.my_status, 'members' in preview],
  ['Lobby fixture', 'COMPETITIVE', 3, 1, null, false]);
 await reject(rpc('read_room_invite_preview_v2', { p_invite_code: 'missing' }), /Room not found/);
 await rpc('join_open_room', { p_invite_code: invite, p_display_name: 'Invited' });
 eq((await rpc('read_room_invite_preview_v2', { p_invite_code: invite })).my_status, 'active');
 await as(db, ids.owner);
 for (let i = 0; i < 8; i++) await command('add_room_player_v2', lobby.room_id, { p_display_name: `L${i}` });
 await as(db, ids.other);
 await rpc('join_open_room', { p_invite_code: invite, p_display_name: 'Watcher' });
 await as(db, ids.owner, 'authenticated', true);
 await reject(rpc('read_room_invite_preview_v2', { p_invite_code: invite }), /Permanent account/);
 await as(db, ids.owner);
 const lg1 = await play(lobby.room_id);
 s = await state(lobby.room_id);
 eq(s.currentPlayers.some(p => s.members.find(m => m.id === p.member_id)?.user_id === ids.other), false, 'Watcher is 11th');
 await reject(command('set_game_lobby_code_v2', lobby.room_id, { p_game_id: lg1, p_code: 'AB CD' }), /Invalid lobby code/);
 await command('set_game_lobby_code_v2', lobby.room_id, { p_game_id: lg1, p_code: ' ABC123 ' });
 eq(await rpc('read_game_lobby_code_v2', { p_game_id: lg1 }), { game_id: lg1, code: 'ABC123', previous_code: null });
 eq(JSON.stringify(await state(lobby.room_id)).includes('ABC123'), false, 'Room state never carries the lobby code');
 await as(db, ids.user);
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg1 })).code, 'ABC123');
 await as(db, ids.other);
 await reject(rpc('read_game_lobby_code_v2', { p_game_id: lg1 }), /Lobby code access denied/);
 await as(db, null, 'anon');
 await reject(rpc('read_game_lobby_code_v2', { p_game_id: lg1 }), /permission denied/);
 await as(db, ids.owner);

 // M: cancel keeps the same ten players and teams, consumes game_no, never scores, hides from history.
 const before = teams(await state(lobby.room_id));
 await command('cancel_game_v2', lobby.room_id, { p_game_id: lg1 });
 s = await state(lobby.room_id);
 eq([s.room.phase_v2, s.preparation.planned_game_no, s.series.blue_wins, s.series.red_wins], ['PREPARING', 2, 0, 0]);
 eq(teams(s).map(([m, slot, team]) => [m, slot, team]), before.map(([m, slot, team]) => [m, slot, team]));
 eq(s.games[0].cancelled_at !== null, true);
 eq(await rpc('read_room_history_v2', { p_room_id: lobby.room_id }), []);
 await reject(command('cancel_game_v2', lobby.room_id, { p_game_id: lg1 }), /INVALID_GAME_STATE/);
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg1 })).code, null, 'Cancel clears the code');
 const lg2 = (await start(lobby.room_id)).game_id;
 await command('set_game_lobby_code_v2', lobby.room_id, { p_game_id: lg2, p_code: 'NEXT9' });
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg2 })).code, 'NEXT9');
 await reject(command('abort_series_v2', lobby.room_id), /INVALID_PHASE/);
 await reject(command('set_room_format_v2', lobby.room_id, { p_room_mode: 'NORMAL', p_best_of: null }), /INVALID_PHASE/);
 await confirm(lobby.room_id, lg2, 'a');
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg2 })).code, null, 'Confirm clears the code');
 s = await state(lobby.room_id);
 eq([s.room.phase_v2, s.series.blue_wins, s.series.complete], ['BETWEEN_GAMES', 1, false]);
 eq((await rpc('read_room_history_v2', { p_room_id: lobby.room_id })).map(g => g.id), [lg2]);

 // D: raise BO only upward and only while the Series runs; score is kept.
 await reject(command('upgrade_series_best_of_v2', lobby.room_id, { p_best_of: 3 }), /INVALID_UPGRADE/);
 await command('upgrade_series_best_of_v2', lobby.room_id, { p_best_of: 5 });
 s = await state(lobby.room_id);
 eq([s.series.best_of, s.room.best_of, s.series.blue_wins], [5, 5, 1]);
 await confirm(lobby.room_id, await play(lobby.room_id), 'a');
 const lg4 = await play(lobby.room_id);
 eq(await rpc('read_game_lobby_code_v2', { p_game_id: lg4 }), { game_id: lg4, code: null, previous_code: 'NEXT9' }, 'Host can reuse the latest code');
 await as(db, ids.user);
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg4 })).previous_code, null, 'Only the Host sees the previous code');
 await as(db, ids.owner);
 await command('set_game_lobby_code_v2', lobby.room_id, { p_game_id: lg4, p_code: 'REUSE1' });
 eq((await rpc('read_game_lobby_code_v2', { p_game_id: lg4 })).code, 'REUSE1');
 await confirm(lobby.room_id, lg4, 'a');
 s = await state(lobby.room_id);
 eq([s.room.phase_v2, s.series.complete, s.series.blue_wins], ['SERIES_COMPLETE', true, 3], 'BO5 ends at 3 wins');
 await reject(command('upgrade_series_best_of_v2', lobby.room_id, { p_best_of: 7 }), /INVALID_UPGRADE/);

 // I: next Series keeps the same ten players and teams.
 const finalTeams = (await rpc('read_game_roster', { p_game_id: lg4 })).players.map(p => [p.member_id, p.slot, p.team]).sort((a, b) => a[1] - b[1]);
 await reject(command('prepare_next_series_v2', lobby.room_id, { p_keep_players: null }), /INVALID_PHASE/);
 await command('prepare_next_series_v2', lobby.room_id, { p_keep_players: true });
 s = await state(lobby.room_id);
 eq(teams(s), finalTeams);
 eq(s.preparation.series_id, null);
 await reject(command('prepare_next_series_v2', lobby.room_id, { p_keep_players: false }), /INVALID_PHASE/);

 // Abort between Games, then switch format; non-host and wrong values are rejected.
 const lg5 = (await start(lobby.room_id)).game_id;
 await confirm(lobby.room_id, lg5, 'b');
 await command('abort_series_v2', lobby.room_id);
 s = await state(lobby.room_id);
 eq([s.room.phase_v2, s.series.complete, s.series.aborted, s.preparation, s.currentPlayers.length], ['SERIES_COMPLETE', true, true, null, 0]);
 await reject(command('set_room_format_v2', lobby.room_id, { p_room_mode: 'NORMAL', p_best_of: 3 }), /Invalid Room configuration/);
 await reject(command('set_room_format_v2', lobby.room_id, { p_room_mode: 'COMPETITIVE', p_best_of: 2 }), /Invalid Room configuration/);
 await command('set_room_format_v2', lobby.room_id, { p_room_mode: 'NORMAL', p_best_of: null });
 s = await state(lobby.room_id);
 eq([s.room.room_mode, s.room.best_of, s.room.phase_v2], ['NORMAL', null, 'MATCH_COMPLETE']);
 await command('rotate_normal_match_v2', lobby.room_id, { p_completed_game_id: lg5, p_action: 'keep' });
 eq((await state(lobby.room_id)).currentPlayers.length, 10);
 await command('set_room_format_v2', lobby.room_id, { p_room_mode: 'COMPETITIVE', p_best_of: 7 });
 eq((await state(lobby.room_id)).room.best_of, 7);

 // Abort before any Game was played lets the Room restart as OPEN in NORMAL.
 const empty = await create('COMPETITIVE', 3, 9);
 await play(empty).then(g => command('cancel_game_v2', empty, { p_game_id: g }));
 await command('abort_series_v2', empty);
 await command('set_room_format_v2', empty, { p_room_mode: 'NORMAL', p_best_of: null });
 eq((await state(empty)).room.phase_v2, 'OPEN');
 await reject(command('prepare_next_series_v2', empty, { p_keep_players: false }), /INVALID_PHASE/);
 eq((await state(empty)).currentPlayers.length, 0);
 await prepare(empty);
 eq((await state(empty)).currentPlayers.length, 10);

 // Non-host accounts and stale versions cannot run any new command.
 const v = await version(db, lobby.room_id);
 for (const actor of [ids.user, ids.other, ids.super]) {
  await as(db, actor);
  for (const [name, extra] of [['set_room_visibility_v2', { p_visibility: 'public' }], ['abort_series_v2', {}],
   ['set_room_format_v2', { p_room_mode: 'NORMAL', p_best_of: null }], ['prepare_next_series_v2', { p_keep_players: true }],
   ['upgrade_series_best_of_v2', { p_best_of: 7 }], ['requeue_room_member_v2', { p_member_id: randomUUID() }],
   ['cancel_game_v2', { p_game_id: lg5 }], ['set_game_lobby_code_v2', { p_game_id: lg5, p_code: 'X1' }]]) {
   await reject(rpc(name, { p_room_id: lobby.room_id, p_version: v, p_command_id: randomUUID(), ...extra }), /organizer|owner|denied/i);
  }
 }
 for (const role of ['anon', 'service_role']) {
  await as(db, null, role);
  await reject(rpc('set_room_visibility_v2', { p_room_id: lobby.room_id, p_version: v, p_command_id: randomUUID(), p_visibility: 'public' }), /permission denied/);
 }
 await as(db, ids.owner);
 await reject(db.query('select * from public.game_lobby_codes'), /permission denied/);

 // F: an administrator adds a Match ID to a Game confirmed without one; stale expectation fails.
 await as(db, null, 'postgres');
 const sql = 'select public.admin_correct_game_match_id($1,$2,$3,$4,$5) value', reason = 'Host sent the Match ID later';
 await reject(db.query(sql, ['case-null', g1, 'guess', 'AOV-1', reason]), /STALE_EXPECTED_MATCH_ID/);
 await db.query(sql, ['case-null', g1, null, 'AOV-1', reason]);
 eq((await db.query('select match_id from public.series_games where id=$1', [g1])).rows[0].match_id, 'AOV-1');
 eq((await db.query(sql, ['case-null', g1, null, 'AOV-1', reason])).rows[0].value.replayed, true);
 await reject(db.query(sql, ['case-cancel', lg1, null, 'AOV-2', reason]), /Confirmed Game required/);
 await reject(db.query('update public.series_games set cancelled_at=null where id=$1', [lg1]), /IMMUTABLE/);
 await reject(db.query('update public.series_games set match_id=null where id=$1', [g1]), /IMMUTABLE/);

 // Upgrade the migration-10 fixture with only the ordinary-room dependencies of 24.
 // No tournament data or tournament operations are simulated here.
 await db.query('alter table public.rooms add column competition_tournament_id uuid, add column competition_team_a_id uuid, add column competition_team_b_id uuid');
 const ordinaryGuard = migration('20261218_18_competition_rooms').match(/create function public\.competition_forbid_ordinary[\s\S]*?\$\$;/);
 assert.ok(ordinaryGuard);
 await db.query(ordinaryGuard[0]);
 await db.query(migration('20261222_23_room_broadcast'));
 await db.query(migration('20261225_24_room_stage_flow'));
 await as(db, ids.owner);
 for (const bo of [null,3,5,7]) {
  const rid = await create(bo ? 'COMPETITIVE' : 'NORMAL', bo);
  const first = await play(rid);
  const initial = await state(rid);
  await command('cancel_game_v2', rid, { p_game_id: first });
  const reset = await state(rid);
  eq(teams(reset), teams(initial));
  eq([reset.preparation.series_id, reset.preparation.planned_game_no, reset.series.complete], [null,1,true]);
  await command('set_room_format_v2', rid, { p_room_mode:'COMPETITIVE', p_best_of:bo ?? 3 });
  await balance(rid);
  const second = await start(rid);
  await confirm(rid, second.game_id);
  const args = { p_loser:'a', p_reason:'AFK', p_confirm:true };
  await reject(command('forfeit_series_v2', rid, args), /INVALID_PHASE/);
  await prepare(rid);
  const third = await start(rid);
  await command('cancel_game_v2', rid, { p_game_id:third.game_id });
  eq((await state(rid)).preparation.series_id, second.series_id);
  await reject(command('set_room_format_v2', rid, { p_room_mode:'NORMAL', p_best_of:null }), /INVALID_PHASE/);
  await reject(command('forfeit_series_v2', rid, { ...args, p_reason:' ' }), /FORFEIT_CONFIRMATION_REQUIRED/);
  const request = { ...args, p_room_id:rid, p_version:await version(db,rid), p_command_id:randomUUID() };
  await as(db, ids.user);
  await reject(rpc('forfeit_series_v2', request), e => e.code === '42501');
  await as(db, ids.owner);
  await rpc('forfeit_series_v2', request);
  eq((await rpc('forfeit_series_v2', request)).replayed, true);
  const final = await state(rid);
  eq([final.room.phase_v2,final.series.forfeit_loser,final.series.blue_wins,final.series.red_wins], ['SERIES_COMPLETE','a',1,0]);
  eq(final.games.filter(g=>g.winner).length,1);
  const {preview} = await rpc('control_broadcast', {p_room:rid,p_op:'preview',p_scene:'win',p_revision:0,p_expected:null});
  eq([preview.blue,preview.red,preview.winner], [1,((bo ?? 3)+1)/2,'b']);
  await reject(db.query('select * from public.room_series_forfeits'), e => e.code === '42501');
  await as(db, null, 'postgres');
  eq((await db.query('select actor_id, reason from public.room_series_forfeits where series_id=$1',[second.series_id])).rows,[{actor_id:ids.owner,reason:'AFK'}]);
  await as(db, ids.owner);
  await command('prepare_next_series_v2',rid,{p_keep_players:true});
  eq((await state(rid)).currentPlayers.length,10);
 }
 await as(db, null, 'postgres');
 const audit = await db.query(readFileSync(new URL('../db/verification/room_modes_v2_postflight.sql', import.meta.url), 'utf8'));
 eq(audit[0].rows.every(r => r.relrowsecurity && r.client_writes_denied && r.guest_denied), true);
 eq(audit[1].rows.every(r => r.sealed && r.roster_valid), true);
 eq(audit[2].rows.every(r => r.score_valid), true);
 console.log(`PASS: ${checks} room flow assertions (host member, visibility, optional Match ID, lobby code, cancel, abort, BO upgrade, format, next Series, requeue, invite preview).`);
} finally { await cluster.stop(); }
