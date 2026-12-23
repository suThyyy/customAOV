import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres();
const db = cluster.db;
const call = async (name, ...args) => (await db.query(`select public.${name}(${args.map((_, i) => `$${i + 1}`).join(',')}) v`, args.map(x => x && typeof x === 'object' ? JSON.stringify(x) : x))).rows[0].v;
const cmd = (id, body) => call('command_broadcast_v2', id, { commandId: randomUUID(), ...body });
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation','20261130_02_room_modes_v2_schema','20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue','20261130_05_games_results_assignments','20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat','20261201_09_admin_result_correction','20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2','20261210_11_community_core','20261210_12_community_event_rooms','20261211_13_room_discovery',
  '20261218_14_team_tournament_schema','20261218_15_competition_graph','20261218_16_competition_commands',
  '20261218_17_competition_progression','20261218_18_competition_rooms','20261218_19_competition_reads',
  '20261221_20_competition_historical_snapshot_room_phase','20261222_21_competition_roster_lock',
  '20261222_22_room_turns','20261222_23_room_broadcast','20261224_27_broadcast_v2']) {
   let sql = migration(name);
   if (name === '20261218_16_competition_commands') sql = sql.replace('select public.competition_assert_core();', 'select true;');
   if (name === '20261218_18_competition_rooms') sql = sql.replace('select public.competition_assert_core(true);', 'select true;');
   await db.query(sql);
  }
 await as(db, ids.owner);
 const room = (await call('create_room_v2', randomUUID(), 'Broadcast fixture', 'NORMAL', null, 'private', 'fun', 'random')).room_id;
 const opened = await call('open_broadcast_v2', room, null);
 const id = opened.channel.id;
 assert.equal(opened.channel.kind, 'room');
 const editing = (await call('read_broadcast_control_v2', id, null)).editing;
 const req = { context: editing.context, scene: 'WAITING', swapSides: false, layoutProfile: 'safe-16x9', durationSeconds: null, showCountdown: false };
 const preview = await call('preview_broadcast_v2', id, req);
 assert.equal(preview.content.scene, 'WAITING');
 assert.equal(preview.content.payload.bestOf, null);
 assert.equal(preview.content.payload.mode, 'neutral');
 const rev = opened.channel.revision;
 const link = await cmd(id, { action: 'ISSUE_LINK', expectedRevision: rev });
 assert.ok(link.channel.grant);
 const published = await cmd(id, { action: 'PUBLISH', expectedRevision: link.channel.revision, sourceVersion: preview.sourceVersion, ...req });
 const output = await call('read_broadcast_output_v2', link.channel.grant, -1, null);
 assert.equal(output.presentation.scene, 'WAITING');
 assert.equal(output.revision, published.channel.revision);
 assert.equal(JSON.stringify(output).includes(room), false);
 const hidden = await cmd(id, { action: 'HIDE', expectedRevision: -1 });
 assert.equal(hidden.channel.revision, published.channel.revision + 1);
 assert.equal((await call('read_broadcast_output_v2', link.channel.grant, -1, null)).presentation, null);
 const draft = await call('save_broadcast_draft_v2', id, { gameRef: editing.context.gameRef, version: 0, slots: [] });
 assert.equal(draft.version, 1);
 await assert.rejects(call('save_broadcast_draft_v2', id, { gameRef: editing.context.gameRef, version: 0, slots: [] }), /REVISION_CONFLICT/);
 await assert.rejects(call('save_broadcast_draft_v2', id, { gameRef: editing.context.gameRef, version: 1,
  slots: [{ memberId: randomUUID(), lane: 'mid', hero: 'Tamyn' }] }), /INVALID_LINEUP/);
 const once = { commandId: randomUUID(), action: 'ISSUE_LINK', expectedRevision: hidden.channel.revision };
 const newLink = await call('command_broadcast_v2', id, once);
 assert.notEqual(newLink.channel.grant, link.channel.grant);
 assert.deepEqual(await call('read_broadcast_output_v2', link.channel.grant, -1, { clientId: randomUUID(), renderedRevision: 0, state: 'rendered' }), { status: 'revoked' });
 const revoked = await cmd(id, { action: 'REVOKE_LINK', expectedRevision: newLink.channel.revision });
 assert.equal((await call('command_broadcast_v2', id, once)).channel.grant, null);
 await assert.rejects(call('command_broadcast_v2', id, { ...once, action: 'HIDE' }), /COMMAND_REUSED/);
 await assert.rejects(call('command_broadcast_v2', id, { ...once, expectedRevision: 0 }), /COMMAND_REUSED/);
 const reopenedLink = await cmd(id, { action: 'ISSUE_LINK', expectedRevision: revoked.channel.revision });
 const ackId = randomUUID();
 await call('read_broadcast_output_v2', reopenedLink.channel.grant, -1, { clientId: ackId, renderedRevision: reopenedLink.channel.revision, state: 'rendered' });
 assert.equal((await call('read_broadcast_control_v2', id, null)).outputs.length, 1);
 await call('read_broadcast_output_v2', reopenedLink.channel.grant, -1, { clientId: randomUUID(), renderedRevision: reopenedLink.channel.revision + 1, state: 'rendered' });
 assert.equal((await call('read_broadcast_control_v2', id, null)).outputs.length, 1);
 await assert.rejects(cmd(id, { action: 'PUBLISH', expectedRevision: published.channel.revision, sourceVersion: preview.sourceVersion, ...req }), /REVISION_CONFLICT/);
 const ended = await cmd(id, { action: 'END', expectedRevision: reopenedLink.channel.revision });
 assert.equal(ended.channel.status, 'ended');
 assert.equal((await call('read_broadcast_output_v2', reopenedLink.channel.grant, -1, null)).status, 'revoked');
 const reopened = await cmd(id, { action: 'REOPEN', expectedRevision: ended.channel.revision });
 assert.equal(reopened.channel.grant, null);
 assert.equal(reopened.channel.status, 'active');
 const connA = await cluster.connect(), connB = await cluster.connect();
 await as(connA, ids.owner); await as(connB, ids.owner);
 const raceBase = await call('read_broadcast_control_v2', id, null);
 const raceReq = { ...req, context: raceBase.editing.context };
 const racePreview = await call('preview_broadcast_v2', id, raceReq);
 const publish = connA.query('select public.command_broadcast_v2($1,$2) v', [id, JSON.stringify({ commandId: randomUUID(), action: 'PUBLISH', expectedRevision: raceBase.channel.revision, sourceVersion: racePreview.sourceVersion, ...raceReq })]).then(x => x.rows[0].v, e => e);
 const hide = connB.query('select public.command_broadcast_v2($1,$2) v', [id, JSON.stringify({ commandId: randomUUID(), action: 'HIDE', expectedRevision: -1 })]).then(x => x.rows[0].v, e => e);
 const [publishedRace, hiddenRace] = await Promise.all([publish, hide]);
 assert.ok(hiddenRace.channel);
 assert.ok(publishedRace.channel || publishedRace.message === 'REVISION_CONFLICT');
 assert.equal((await call('read_broadcast_control_v2', id, null)).published.presentation, null);
 await assert.rejects(cmd(id, { action: 'REPLAY', expectedRevision: (await call('read_broadcast_control_v2', id, null)).channel.revision, presentationId: randomUUID() }), /NOTHING_TO_REPLAY/);
 await cmd(id, { action: 'ISSUE_LINK', expectedRevision: (await call('read_broadcast_control_v2', id, null)).channel.revision });
 const roomVersion = async () => (await call('read_room_state_v2', room)).version;
 for (let i = 0; i < 10; i++) await call('add_room_player_v2', room, await roomVersion(), randomUUID(), `Reserve ${i}`);
 let roomState = await call('read_room_state_v2', room);
 await call('prepare_game_v2', room, roomState.version, randomUUID());
 roomState = await call('read_room_state_v2', room);
 let edit = (await call('read_broadcast_control_v2', id, null)).editing;
 let waitPreview = await call('preview_broadcast_v2', id, { ...req, context: edit.context });
 assert.equal(waitPreview.content.payload.mode, 'neutral');
 const lineup = roomState.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' }));
 await call('save_preparation_lineup_v2', room, roomState.version, randomUUID(), roomState.preparation.id, lineup);
 edit = (await call('read_broadcast_control_v2', id, null)).editing;
 waitPreview = await call('preview_broadcast_v2', id, { ...req, context: edit.context });
 assert.equal(waitPreview.content.payload.mode, 'teams');
 assert.equal(waitPreview.content.payload.slots.length, 10);
 assert.equal(waitPreview.content.payload.reserveCount, 1);
 const slots = edit.members.map((m, i) => ({ memberId: m.memberId, lane: ['top','jungle','mid','adc','support'][i % 5], hero: 'Tamyn' }));
 const saved = await call('save_broadcast_draft_v2', id, { gameRef: edit.context.gameRef, version: 0, slots });
 assert.equal(saved.slots.length, 10);
 const lineupReq = { ...req, context: edit.context, scene: 'LINEUP', durationSeconds: 5, showCountdown: true };
 const lineupPreview = await call('preview_broadcast_v2', id, lineupReq);
 assert.deepEqual(lineupPreview.errors, []);
 assert.ok(lineupPreview.warnings.includes('DUPLICATE_HERO'));
 const liveRev = (await call('read_broadcast_control_v2', id, null)).channel.revision;
 const live = await cmd(id, { action: 'PUBLISH', expectedRevision: liveRev, sourceVersion: lineupPreview.sourceVersion, ...lineupReq });
 const firstPresentation = live.published.presentation.presentationId;
 assert.equal(live.published.presentation.payload.slots.length, 10);
 const skipped = await cmd(id, { action: 'SKIP_INTRO', expectedRevision: live.channel.revision, presentationId: firstPresentation });
 assert.equal(skipped.published.presentation.expiresAt, live.published.presentation.expiresAt);
 assert.equal(skipped.published.presentation.payload.introSkipped, true);
 await assert.rejects(cmd(id, { action: 'REPLAY', expectedRevision: skipped.channel.revision, presentationId: randomUUID() }), /NOTHING_TO_REPLAY/);
 await as(db, null, 'postgres');
 await db.query("update public.broadcast_v2_channels set presentation=jsonb_set(presentation,'{expiresAt}',to_jsonb((clock_timestamp()-interval '1 second')::text)) where id=$1", [id]);
 await as(db, ids.owner);
 const expired = await call('read_broadcast_output_v2', null, -1, null);
 assert.deepEqual(expired, { status: 'revoked' });
 const liveGrant = (await call('read_broadcast_control_v2', id, null)).channel.grant;
 assert.equal((await call('read_broadcast_output_v2', liveGrant, skipped.channel.revision, null)).presentation, null);
 const replay = await cmd(id, { action: 'REPLAY', expectedRevision: skipped.channel.revision, presentationId: firstPresentation });
 assert.notEqual(replay.published.presentation.presentationId, firstPresentation);
 assert.equal(replay.published.presentation.payload.introSkipped, false);
 assert.ok(Date.parse(replay.published.presentation.expiresAt)>Date.now());
 await call('control_broadcast', room, 'preview', 'wait', 0, null);
 await as(db, ids.user);
 await assert.rejects(call('read_broadcast_control_v2', id, null), /FORBIDDEN|organizer|owner/i);
 await as(db, null, 'anon');
 await assert.rejects(call('open_broadcast_v2', room, null), /permission denied/i);
 console.log('PASS: broadcast v2 migration, room control, preview, output, hide and role gates');
} finally { await cluster.stop(); }
