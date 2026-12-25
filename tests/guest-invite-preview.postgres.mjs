// Disposable native PostgreSQL only: npm run test:guest-invite-preview
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as, version } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const eq = (a, b, message) => { assert.deepEqual(a, b, message); checks++; };
const ok = (value, message) => { assert.ok(value, message); checks++; };
const reject = async (work, check) => { await assert.rejects(work, check); checks++; };
const rpc = async (name, args = {}) => {
 const entries = Object.entries(args);
 if (!/^[a-z_0-9]+$/.test(name) || entries.some(([k]) => !/^p_[a-z_0-9]+$/.test(k))) throw Error('Unsafe fixture identifier');
 return (await db.query(
  `select public.${name}(${entries.map(([k], i) => `${k}=>$${i + 1}`).join(',')}) value`,
  entries.map(([, v]) => v && typeof v === 'object' ? JSON.stringify(v) : v),
 )).rows[0].value;
};
const verifySql = name => readFileSync(new URL(`../db/verification/release_31_${name}.sql`, import.meta.url), 'utf8');
const runVerify = async (name, verdict, expectedFailed) => {
 await db.query('begin transaction read only');
 let rows;
 try { rows = (await db.query(verifySql(name))).rows; } finally { await db.query('rollback'); }
 const failed = rows.filter(r => r.ok !== true).map(r => r.name);
 eq(rows[0].verdict, verdict, `${name} verdict: ${JSON.stringify(rows.filter(r => r.ok !== true))}`);
 if (expectedFailed) {
  for (const item of expectedFailed) ok(failed.includes(item), `${name} should fail ${item}, got ${failed}`);
 } else {
  eq(failed, [], `${name} failed checks`);
 }
 return rows;
};
const brokenPostflight = async (change, expectedFailed) => {
 await db.query('begin');
 try {
  await db.query(change);
  const rows = (await db.query(verifySql('postflight'))).rows;
  eq(rows[0].verdict, 'STOP');
  eq(rows.filter(r => r.ok !== true).map(r => r.name), expectedFailed);
 } finally { await db.query('rollback'); }
};
const loginSuperAal2 = async () => {
 await db.query('reset role');
 await db.query("select set_config('request.jwt.claims',$1,false)",
  [JSON.stringify({ sub: ids.super, role: 'authenticated', is_anonymous: false, aal: 'aal2' })]);
 await db.query('set role authenticated');
};

const expectedKeys = [
 'active_members', 'best_of', 'host_name', 'my_status', 'phase',
 'play_style', 'room_id', 'room_mode', 'room_name', 'status', 'visibility',
];

try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column if not exists email_confirmed_at timestamptz');

 const before28 = [
  '20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms',
  '20261211_13_room_discovery', '20261218_14_team_tournament_schema', '20261218_15_competition_graph',
  '20261218_16_competition_commands', '20261218_17_competition_progression', '20261218_18_competition_rooms',
  '20261218_19_competition_reads', '20261221_20_competition_historical_snapshot_room_phase',
  '20261222_21_competition_roster_lock', '20261222_22_room_turns', '20261222_23_room_broadcast',
  '20261222_24_platform_admin_accounts', '20261222_25_platform_admin_config', '20261222_26_platform_admin_moderation',
  '20261224_27_broadcast_v2',
 ];
 for (const name of before28) {
  const sql = migration(name).replace(/^select public\.competition_assert_core\([^)]*\);/gm, '');
  try { await db.query(sql); } catch (e) { throw new Error(`${name}: ${e.message}`); }
 }

 // Preflight and migration 31 must refuse to run before migration 28 is in place.
 await runVerify('preflight', 'STOP', ['migration 28 guards', 'migration 28 triggers']);
 await reject(db.query(migration('20261225_31_guest_invite_preview')), /Apply 20261224_28 first/);
 await db.query('rollback');

 // Apply migration 28, plus Supabase default privileges to ensure 31 revokes PUBLIC/service_role cleanly.
 await db.query(migration('20261224_28_broadcast_v2_feature'));
 await db.query(migration('20261225_24_room_stage_flow'));
 for (const role of ['anon', 'authenticated', 'service_role']) {
  await db.query(`alter default privileges in schema public grant all on functions to ${role}`);
 }

 // Preflight READY before 31; postflight STOP before 31.
 await runVerify('preflight', 'READY');
 await runVerify('postflight', 'STOP', ['preview definition', 'preview grants']);

 // Apply migration 31 with CRLF line endings (simulating SQL Editor paste on Windows).
 await db.query(migration('20261225_31_guest_invite_preview').replace(/\r?\n/g, '\r\n'));

 // Postflight DONE after 31; preflight now refuses (STOP); second run of 31 refuses.
 await runVerify('postflight', 'DONE');
 await runVerify('preflight', 'STOP', ['migration 10 definition', 'not applied yet']);
 await reject(db.query(migration('20261225_31_guest_invite_preview')), /differs from 20261210_10/);
 await db.query('rollback');

 // Postflight catches grant regressions on room RPCs and preview grants.
 await brokenPostflight('grant execute on function public.discover_rooms_v2() to anon',
  ['anon denied discover_rooms_v2()', 'only allowed v2 anon rpcs']);
 await brokenPostflight('grant execute on function public.read_room_state_v2(uuid) to anon',
  ['anon denied read_room_state_v2(uuid)', 'only allowed v2 anon rpcs']);
 await brokenPostflight('grant execute on function public.join_open_room(text,text) to anon',
  ['anon denied join_open_room(text,text)']);
 await brokenPostflight('grant execute on function public.read_room_invite_preview_v2(text) to service_role',
  ['preview grants']);
 await brokenPostflight('grant execute on function public.read_room_invite_preview_v2(text) to public',
  ['preview grants']);

 // ---------- Room fixtures ----------
 // 1) Public open COMPETITIVE BO3 room with Host (owner), active member (user), left member (leaver),
 //    kicked account (other), host-added guest players, and an active Game with a secret lobby code.
 const leaver = randomUUID();
 await db.query('insert into auth.users(id,email) values($1,$2)', [leaver, 'leaver@example.invalid']);

 await as(db, ids.owner);
 const publicRoom = (await rpc('create_room_v2', {
  p_command_id: randomUUID(), p_name: 'Public BO3 Preview', p_room_mode: 'COMPETITIVE',
  p_best_of: 3, p_visibility: 'public', p_style: 'tryhard', p_mode: 'random',
 })).room_id;
 const publicInvite = (await rpc('read_room_state_v2', { p_room_id: publicRoom })).room.invite_code;
 ok(/^[0-9a-f]{36}$/.test(publicInvite), 'v2 room invite code is 36 hex chars (144 bits)');

 // Join user (stays active), other (gets kicked), leaver (leaves).
 await as(db, ids.user);
 await rpc('join_open_room', { p_invite_code: publicInvite, p_display_name: 'Active User' });
 await as(db, ids.other);
 await rpc('join_open_room', { p_invite_code: publicInvite, p_display_name: 'Kicked User' });
 await as(db, leaver);
 await rpc('join_open_room', { p_invite_code: publicInvite, p_display_name: 'Left User' });
 await rpc('leave_open_room', { p_room_id: publicRoom });

 await as(db, ids.owner);
 const otherMemberId = (await rpc('read_room_state_v2', { p_room_id: publicRoom }))
  .members.find(m => m.user_id === ids.other).id;
 await rpc('kick_room_member_v2', {
  p_room_id: publicRoom, p_version: await version(db, publicRoom), p_command_id: randomUUID(), p_member_id: otherMemberId,
 });
 // Add 8 guest players (total 10 active: owner + user + 8 guests), start a game, and set a lobby code.
 for (let i = 0; i < 8; i++) {
  await rpc('add_room_player_v2', {
   p_room_id: publicRoom, p_version: await version(db, publicRoom), p_command_id: randomUUID(), p_display_name: `Guest ${i}`,
  });
 }
 await rpc('prepare_game_v2', { p_room_id: publicRoom, p_version: await version(db, publicRoom), p_command_id: randomUUID() });
 const prepState = await rpc('read_room_state_v2', { p_room_id: publicRoom });
 await rpc('save_preparation_lineup_v2', {
  p_room_id: publicRoom, p_version: prepState.version, p_command_id: randomUUID(),
  p_preparation_id: prepState.preparation.id,
  p_players: prepState.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' })),
 });
 const gameId = (await rpc('start_game_v2', {
  p_room_id: publicRoom, p_version: await version(db, publicRoom), p_command_id: randomUUID(), p_preparation_id: prepState.preparation.id,
 })).game_id;
 await rpc('set_game_lobby_code_v2', {
  p_room_id: publicRoom, p_version: await version(db, publicRoom), p_command_id: randomUUID(),
  p_game_id: gameId, p_code: 'SECRET99',
 });

 // 2) Private open NORMAL room.
 const privateRoom = (await rpc('create_room_v2', {
  p_command_id: randomUUID(), p_name: 'Private Fun Room', p_room_mode: 'NORMAL',
  p_best_of: null, p_visibility: 'private', p_style: 'fun', p_mode: 'random',
 })).room_id;
 const privateInvite = (await rpc('read_room_state_v2', { p_room_id: privateRoom })).room.invite_code;

 // 3) Closed v2 room.
 const closedRoom = (await rpc('create_room_v2', {
  p_command_id: randomUUID(), p_name: 'Closed Preview Room', p_room_mode: 'NORMAL',
  p_best_of: null, p_visibility: 'public', p_style: 'fun', p_mode: 'random',
 })).room_id;
 const closedInvite = (await rpc('read_room_state_v2', { p_room_id: closedRoom })).room.invite_code;
 await rpc('close_room_v2', { p_room_id: closedRoom, p_version: await version(db, closedRoom), p_command_id: randomUUID() });

 // 4) Legacy v1 room (must still return Room not found).
 const legacyRoom = (await rpc('create_series_room', {
  p_name: 'Legacy v1 Room', p_best_of: 3, p_visibility: 'public', p_style: 'fun', p_mode: 'random',
 }));
 const legacyInvite = legacyRoom.invite_code;

 const assertNoLeaks = (preview, inviteCode) => {
  eq(Object.keys(preview).sort(), expectedKeys);
  const raw = JSON.stringify(preview);
  eq(raw.includes('SECRET99'), false, 'never leaks lobby code');
  eq(raw.includes(inviteCode), false, 'never echoes invite code');
  eq(raw.includes(ids.owner), false, 'never leaks host user id');
  eq(raw.includes(ids.user), false, 'never leaks member user id');
  eq(raw.includes(ids.other), false, 'never leaks kicked user id');
  eq(raw.includes('Active User'), false, 'never leaks member names');
  eq('members' in preview, false, 'never includes members key');
 };

 const expectedPublicGuest = {
  room_id: publicRoom,
  room_name: 'Public BO3 Preview',
  room_mode: 'COMPETITIVE',
  best_of: 3,
  play_style: 'tryhard',
  visibility: 'public',
  status: 'open',
  phase: 'IN_GAME',
  host_name: 'owner',
  active_members: 10,
  my_status: null,
 };

 // ---------- Valid codes as anon (no sub, and forged sub while role=anon) ----------
 for (const sub of [null, ids.owner, ids.user]) {
  await as(db, sub, 'anon');
  const pub = await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite });
  eq(pub, expectedPublicGuest);
  assertNoLeaks(pub, publicInvite);

  // Whitespace trimming works identically.
  eq(await rpc('read_room_invite_preview_v2', { p_invite_code: `  ${publicInvite}  ` }), expectedPublicGuest);

  // Private room works by invite code.
  const priv = await rpc('read_room_invite_preview_v2', { p_invite_code: privateInvite });
  eq(priv, {
   room_id: privateRoom,
   room_name: 'Private Fun Room',
   room_mode: 'NORMAL',
   best_of: null,
   play_style: 'fun',
   visibility: 'private',
   status: 'open',
   phase: 'OPEN',
   host_name: 'owner',
   active_members: 1,
   my_status: null,
  });
  assertNoLeaks(priv, privateInvite);

  // Closed room returns status='closed', phase='CLOSED'.
  const closed = await rpc('read_room_invite_preview_v2', { p_invite_code: closedInvite });
  eq(closed, {
   room_id: closedRoom,
   room_name: 'Closed Preview Room',
   room_mode: 'NORMAL',
   best_of: null,
   play_style: 'fun',
   visibility: 'public',
   status: 'closed',
   phase: 'CLOSED',
   host_name: 'owner',
   active_members: 1,
   my_status: null,
  });
  assertNoLeaks(closed, closedInvite);
 }

 // ---------- Valid codes as anonymous-auth session ----------
 // Both a fresh anonymous UUID and an existing member's UUID marked is_anonymous=true must get my_status=null.
 for (const anonUid of [randomUUID(), ids.owner, ids.user, ids.other]) {
  await as(db, anonUid, 'authenticated', true);
  const pub = await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite });
  eq(pub, expectedPublicGuest);
  assertNoLeaks(pub, publicInvite);
  eq((await rpc('read_room_invite_preview_v2', { p_invite_code: privateInvite })).my_status, null);
  eq((await rpc('read_room_invite_preview_v2', { p_invite_code: closedInvite })).status, 'closed');
 }

 // ---------- Permanent accounts (host, active member, left, kicked, non-member) ----------
 await as(db, ids.owner);
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), { ...expectedPublicGuest, my_status: 'active' });
 await as(db, ids.user);
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), { ...expectedPublicGuest, my_status: 'active' });
 await as(db, leaver);
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), { ...expectedPublicGuest, my_status: 'left' });
 await as(db, ids.other);
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), { ...expectedPublicGuest, my_status: 'kicked' });
 await as(db, ids.super);
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), expectedPublicGuest);

 // ---------- Wrong, null, blank, and legacy v1 codes raise uniform P0002 'Room not found' ----------
 const isRoomNotFound = e => e.code === 'P0002' && e.message === 'Room not found';
 for (const caller of [
  () => as(db, null, 'anon'),
  () => as(db, randomUUID(), 'authenticated', true),
  () => as(db, ids.user),
 ]) {
  await caller();
  for (const badCode of ['wrong-code-does-not-exist', '', '   ', null, legacyInvite]) {
   await reject(rpc('read_room_invite_preview_v2', { p_invite_code: badCode }), isRoomNotFound);
  }
 }

 // ---------- service_role has no EXECUTE ----------
 await as(db, null, 'service_role');
 await reject(rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), /permission denied/);

 // ---------- Platform maintenance and 'room' switch off do not block preview reads ----------
 await loginSuperAal2();
 const cfg = await rpc('read_app_config_admin', { p_key: 'settings' });
 await rpc('apply_app_config', {
  p_key: 'settings', p_expected_version: cfg.version,
  p_value: { ...cfg.value, room: false }, p_reason: 'Test room switch off',
 });
 await rpc('start_maintenance', { p_delay_minutes: 0, p_minutes: 20, p_reason: 'Test maintenance read' });
 await as(db, null, 'anon');
 eq(await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite }), expectedPublicGuest);
 await as(db, ids.user);
 eq((await rpc('read_room_invite_preview_v2', { p_invite_code: publicInvite })).my_status, 'active');
 await loginSuperAal2();
 await rpc('stop_maintenance');

 // ---------- Denial for anon on other room RPCs and room tables ----------
 await as(db, null, 'anon');
 const v = 1;
 const anonDeniedCalls = [
  ['read_room_state_v2', { p_room_id: publicRoom }],
  ['read_room_history_v2', { p_room_id: publicRoom }],
  ['read_game_detail_v2', { p_game_id: gameId }],
  ['read_game_lobby_code_v2', { p_game_id: gameId }],
  ['read_game_roster', { p_game_id: gameId }],
  ['read_room_capabilities', { p_room_id: publicRoom }],
  ['read_open_room_state', { p_room_id: publicRoom }],
  ['read_public_game_results', { p_room_id: publicRoom }],
  ['read_competition_room', { p_room_id: publicRoom }],
  ['discover_rooms_v2', {}],
  ['discover_series_rooms', {}],
  ['join_open_room', { p_invite_code: publicInvite, p_display_name: 'Guest' }],
  ['leave_open_room', { p_room_id: publicRoom }],
  ['create_room_v2', { p_command_id: randomUUID(), p_name: 'Anon Room', p_room_mode: 'NORMAL' }],
  ['configure_room_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_style: 'fun', p_mode: 'random' }],
  ['set_room_visibility_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_visibility: 'private' }],
  ['set_room_format_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_room_mode: 'NORMAL', p_best_of: null }],
  ['prepare_game_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID() }],
  ['add_room_player_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_display_name: 'X' }],
  ['close_room_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID() }],
  ['kick_room_member_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_member_id: otherMemberId }],
  ['requeue_room_member_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_member_id: otherMemberId }],
  ['set_game_lobby_code_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_game_id: gameId, p_code: 'NOPE' }],
  ['cancel_game_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_game_id: gameId }],
  ['abort_series_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID() }],
  ['upgrade_series_best_of_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_best_of: 5 }],
  ['prepare_next_series_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_keep_players: true }],
  ['rotate_normal_match_v2', { p_room_id: publicRoom, p_version: v, p_command_id: randomUUID(), p_completed_game_id: gameId, p_action: 'keep' }],
  ['close_room_as_platform', { p_id: publicRoom, p_reason: 'Anon attempt' }],
 ];
 for (const [fn, args] of anonDeniedCalls) {
  await reject(rpc(fn, args), /permission denied/);
 }
 for (const tbl of ['rooms', 'room_members', 'room_queue_entries', 'room_current_players', 'game_lobby_codes']) {
  await reject(db.query(`select * from public.${tbl}`), /permission denied/);
 }

 console.log(`PASS: ${checks} guest invite preview assertions (preflight/postflight, anon, anonymous-auth, permanent/kicked/left, private/closed/v1/blank/wrong, maintenance/switch, anon RPC & table denial).`);
} finally {
 await cluster.stop();
}
