import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres();
const db = cluster.db;
const call = async (name, ...args) => (await db.query(`select public.${name}(${args.map((_, i) => `$${i + 1}`).join(',')}) v`, args.map(x => x && typeof x === 'object' ? JSON.stringify(x) : x))).rows[0].v;
const cmd = (id, body) => call('command_broadcast_v2', id, { commandId: randomUUID(), ...body });
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column if not exists email_confirmed_at timestamptz');
 for (const name of ['20261130_01_game_roster_foundation','20261130_02_room_modes_v2_schema','20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue','20261130_05_games_results_assignments','20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat','20261201_09_admin_result_correction','20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2','20261210_11_community_core','20261210_12_community_event_rooms','20261211_13_room_discovery',
  '20261218_14_team_tournament_schema','20261218_15_competition_graph','20261218_16_competition_commands',
  '20261218_17_competition_progression','20261218_18_competition_rooms','20261218_19_competition_reads',
  '20261221_20_competition_historical_snapshot_room_phase','20261222_21_competition_roster_lock',
  '20261222_22_room_turns','20261222_23_room_broadcast','20261222_24_platform_admin_accounts',
  '20261222_25_platform_admin_config','20261222_26_platform_admin_moderation','20261224_27_broadcast_v2',
  '20261224_28_broadcast_v2_feature']) {
   let sql = migration(name);
   // bootstrap installs equivalent Core guards but cannot reproduce the production source fingerprints.
   if (name === '20261218_16_competition_commands') sql = sql.replace('select public.competition_assert_core();', 'select true;');
   if (name === '20261218_18_competition_rooms') sql = sql.replace('select public.competition_assert_core(true);', 'select true;');
   if (/^20261224_2[78]_/.test(name)) {
    const pre = readFileSync(new URL(`../db/verification/release_${name.slice(9, 11)}_preflight.sql`, import.meta.url), 'utf8');
    assert.ok((await db.query(pre)).rows.every(row => row.ok));
   }
   try { await db.query(sql); } catch (error) { error.message = `${name}: ${error.message}`; throw error; }
  }
 for (const release of [27, 28]) {
  const post = readFileSync(new URL(`../db/verification/release_${release}_postflight.sql`, import.meta.url), 'utf8');
  assert.ok((await db.query(post)).rows.every(row => row.ok));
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
 const waitingRoom = (await call('create_room_v2', randomUUID(), 'Neutral waiting fixture', 'NORMAL', null,
  'private', 'fun', 'random')).room_id;
 const waitingChannel = (await call('open_broadcast_v2', waitingRoom, null)).channel;
 const waitingReq = { ...req, context: (await call('read_broadcast_control_v2', waitingChannel.id, null)).editing.context };
 const waitingPreview = await call('preview_broadcast_v2', waitingChannel.id, waitingReq);
 await cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: 0, sourceVersion: waitingPreview.sourceVersion, ...waitingReq });
 assert.equal((await call('read_broadcast_control_v2', waitingChannel.id, null)).published.stale, null);
 await call('add_room_player_v2', waitingRoom, (await call('read_room_state_v2', waitingRoom)).version,
  randomUUID(), 'New arrival');
 assert.equal((await call('read_broadcast_control_v2', waitingChannel.id, null)).published.stale, 'ROSTER');
 for (let i = 0; i < 9; i++) await call('add_room_player_v2', waitingRoom,
  (await call('read_room_state_v2', waitingRoom)).version, randomUUID(), `Waiting ${i}`);
 await call('prepare_game_v2', waitingRoom, (await call('read_room_state_v2', waitingRoom)).version, randomUUID());
 const waitingPrepared = await call('read_room_state_v2', waitingRoom);
 await call('save_preparation_lineup_v2', waitingRoom, waitingPrepared.version, randomUUID(), waitingPrepared.preparation.id,
  waitingPrepared.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' })));
 const readyWaitingReq = { ...req, context: (await call('read_broadcast_control_v2', waitingChannel.id, null)).editing.context };
 const readyWaitingPreview = await call('preview_broadcast_v2', waitingChannel.id, readyWaitingReq);
 await cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: 1,
  sourceVersion: readyWaitingPreview.sourceVersion, ...readyWaitingReq });
 await call('start_game_v2', waitingRoom, (await call('read_room_state_v2', waitingRoom)).version,
  randomUUID(), (await call('read_room_state_v2', waitingRoom)).preparation.id);
 assert.equal((await call('read_broadcast_control_v2', waitingChannel.id, null)).published.stale, null);
 assert.equal((await call('read_broadcast_control_v2', id, null)).channel.revision, opened.channel.revision);
 assert.notEqual((await call('preview_broadcast_v2', id, { ...req, swapSides: true })).sourceVersion, preview.sourceVersion);
 assert.equal(preview.content.payload.bestOf, null);
 assert.equal(preview.content.payload.mode, 'neutral');
 const rev = opened.channel.revision;
 const link = await cmd(id, { action: 'ISSUE_LINK', expectedRevision: rev });
 assert.ok(link.channel.grant);
 const published = await cmd(id, { action: 'PUBLISH', expectedRevision: link.channel.revision, sourceVersion: preview.sourceVersion, ...req });
 await call('read_broadcast_output_v2', link.channel.grant, -1,
  { clientId: randomUUID(), renderedRevision: link.channel.revision, state: 'rendered' });
 assert.equal((await call('read_broadcast_control_v2', id, null)).outputs.length, 0);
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
  slots: [{ memberId: randomUUID(), lane: 'mid', hero: 'Tamyn' }] }), /ROSTER_CHANGED/);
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
 assert.equal(waitPreview.content.payload.slots.length, 10);
 assert.equal(waitPreview.content.payload.reserveCount, 1);
 const lineup = roomState.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' }));
 await call('save_preparation_lineup_v2', room, roomState.version, randomUUID(), roomState.preparation.id, lineup);
 edit = (await call('read_broadcast_control_v2', id, null)).editing;
 waitPreview = await call('preview_broadcast_v2', id, { ...req, context: edit.context });
 assert.equal(waitPreview.content.payload.mode, 'teams');
 assert.equal(waitPreview.content.payload.slots.length, 10);
 assert.equal(waitPreview.content.payload.reserveCount, 1);
 const slots = edit.members.map((m, i) => ({ memberId: m.memberId, lane: ['top','jungle','mid','adc','support'][i % 5], hero: 'Tamyn' }));
 const incompleteReq = { ...req, context: edit.context, scene: 'LINEUP', durationSeconds: 5 };
 const incomplete = await call('preview_broadcast_v2', id, incompleteReq);
 assert.equal(incomplete.errors.filter(x => x.code === 'INCOMPLETE_LINEUP').length, 10);
 await assert.rejects(cmd(id, { action: 'PUBLISH', expectedRevision: (await call('read_broadcast_control_v2', id, null)).channel.revision,
  sourceVersion: incomplete.sourceVersion, ...incompleteReq }),
  e => e.message === 'INCOMPLETE_LINEUP' && JSON.parse(e.detail).slots[0].missing.includes('hero'));
 const saved = await call('save_broadcast_draft_v2', id, { gameRef: edit.context.gameRef, version: edit.draft.version, slots });
 assert.equal(saved.slots.length, 10);
 const lineupReq = { ...req, context: edit.context, scene: 'LINEUP', durationSeconds: 5, showCountdown: true };
 const lineupPreview = await call('preview_broadcast_v2', id, lineupReq);
 assert.deepEqual(lineupPreview.errors, []);
 assert.ok(lineupPreview.warnings.includes('DUPLICATE_HERO'));
 assert.equal(lineupPreview.warnings.includes('DUPLICATE_LANE'), false);
 assert.equal(lineupPreview.content.payload.slots.at(-1).name, edit.members.find(m => m.slot === 10).name);
 for (const bad of [{ ...req, scene: null }, { ...req, layoutProfile: null }, { ...req, durationSeconds: undefined },
  { ...req, context: { roomId: 'bad', gameRef: edit.context.gameRef } }]) {
  await assert.rejects(call('preview_broadcast_v2', id, bad), /INVALID_REQUEST/);
 }
 await assert.rejects(call('save_broadcast_draft_v2', id, { gameRef: 'bad:1', version: 0, slots: [] }), /INVALID_REQUEST/);
 await assert.rejects(call('save_broadcast_draft_v2', id, { gameRef: edit.context.gameRef, version: edit.draft.version,
  slots: [{ memberId: 'not-a-uuid', lane: null, hero: null }] }), /INVALID_REQUEST/);
 const liveRev = (await call('read_broadcast_control_v2', id, null)).channel.revision;
 const live = await cmd(id, { action: 'PUBLISH', expectedRevision: liveRev, sourceVersion: lineupPreview.sourceVersion, ...lineupReq });
 const firstPresentation = live.published.presentation.presentationId;
 assert.equal(live.published.presentation.payload.slots.length, 10);
 assert.equal(live.published.replayPresentationId, firstPresentation);
 assert.equal(JSON.stringify(live.published.presentation).includes(edit.members[0].memberId), false);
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
 assert.equal((await call('read_broadcast_control_v2', id, null)).published.stale, null);
 const replay = await cmd(id, { action: 'REPLAY', expectedRevision: skipped.channel.revision, presentationId: firstPresentation });
 assert.notEqual(replay.published.presentation.presentationId, firstPresentation);
 assert.equal(replay.published.presentation.payload.introSkipped, false);
 assert.ok(Date.parse(replay.published.presentation.expiresAt)>Date.now());
 roomState = await call('read_room_state_v2', room);
 const startedGame = await call('start_game_v2', room, roomState.version, randomUUID(), roomState.preparation.id);
 const startedEdit = (await call('read_broadcast_control_v2', id, null)).editing;
 assert.equal((await call('read_broadcast_control_v2', id, null)).published.replayPresentationId, null);
 assert.equal((await call('read_broadcast_control_v2', id, null)).published.stale, null);
 assert.equal(startedEdit.draft.version, saved.version);
 assert.notEqual(startedEdit.context.gameRef, edit.context.gameRef);
 const resultReq = { ...req, scene: 'RESULT_FRAME', context: startedEdit.result.context };
 const pending = await call('preview_broadcast_v2', id, resultReq);
 assert.deepEqual(pending.content.payload.result, { status: 'pending' });
 assert.equal(JSON.stringify(pending.content).includes(room), false);
 await as(db, null, 'postgres');
 await db.query('delete from public.broadcast_v2_drafts where channel_id=$1 and game_ref=$2', [id, startedEdit.context.gameRef]);
 await as(db, ids.owner);
 const heroRows = (await db.query('select hero from public.series_hero_catalog order by hero limit 10')).rows;
 roomState = await call('read_room_state_v2', room);
 const assigned = roomState.currentPlayers.map((p, i) => ({ member_id: p.member_id, lane: ['top','jungle','mid','adc','support'][i % 5], hero: heroRows[i].hero }));
 await call('assign_game_v2', room, roomState.version, randomUUID(), startedGame.game_id, 'manual', assigned);
 const seededEdit = (await call('read_broadcast_control_v2', id, null)).editing;
 assert.equal(seededEdit.draft.version, 0);
 assert.equal(seededEdit.draft.slots.length, 10);
 assert.equal(seededEdit.draft.slots[0].hero != null, true);
 assert.equal((await call('preview_broadcast_v2', id, { ...lineupReq, context: seededEdit.context })).warnings.includes('DUPLICATE_LANE'), false);
 roomState = await call('read_room_state_v2', room);
 await call('confirm_game_result_v2', room, roomState.version, randomUUID(), startedGame.game_id, `Match-${randomUUID()}`, 'a', true);
 const doneEdit = (await call('read_broadcast_control_v2', id, null)).editing;
 assert.equal(doneEdit.result.status, 'game_won');
 const donePreview = await call('preview_broadcast_v2', id, { ...resultReq, context: doneEdit.result.context });
 assert.deepEqual(donePreview.content.payload.result, { status: 'game_won', winner: 'blue' });
 const staleMember = randomUUID();
 await as(db, null, 'postgres');
 await db.query("insert into public.broadcast_v2_drafts(channel_id,actor_id,game_ref,version,slots) values($1,$2,$3,1,$4)",
  [id, ids.owner, doneEdit.context.gameRef, JSON.stringify([{ memberId: staleMember, lane: 'mid', hero: 'Tamyn' }])]);
 await as(db, ids.owner);
 const staleReq = { ...lineupReq, context: doneEdit.context };
 const stalePreview = await call('preview_broadcast_v2', id, staleReq);
 assert.ok(stalePreview.errors.some(x => x.code === 'ROSTER_CHANGED'));
 await assert.rejects(cmd(id, { action: 'PUBLISH', expectedRevision: (await call('read_broadcast_control_v2', id, null)).channel.revision,
  sourceVersion: stalePreview.sourceVersion, ...staleReq }), e => e.message === 'ROSTER_CHANGED' && JSON.parse(e.detail).memberIds.includes(staleMember));
 const ackWriter = await cluster.connect(), ackReader = await cluster.connect();
 await as(ackWriter, ids.owner); await as(ackReader, null, 'anon');
 await ackWriter.query('begin');
 const beforeRotate = (await call('read_broadcast_control_v2', id, null)).channel;
 await ackWriter.query('select public.command_broadcast_v2($1,$2)', [id, JSON.stringify({ commandId: randomUUID(), action: 'ISSUE_LINK', expectedRevision: beforeRotate.revision })]);
 const lateAck = ackReader.query('select public.read_broadcast_output_v2($1,$2,$3) v',
  [beforeRotate.grant, -1, JSON.stringify({ clientId: randomUUID(), renderedRevision: beforeRotate.revision, state: 'rendered' })]);
 await new Promise(resolve => setTimeout(resolve, 30));
 await ackWriter.query('commit');
 assert.deepEqual((await lateAck).rows[0].v, { status: 'revoked' });
 assert.equal((await call('read_broadcast_control_v2', id, null)).outputs.length, 0);
 const cascade = (await db.query("select confdeltype from pg_constraint where conrelid='public.broadcast_v2_channels'::regclass and confrelid='public.rooms'::regclass")).rows;
 assert.deepEqual(cascade.map(x => x.confdeltype), ['c']);
 assert.deepEqual((await db.query("select confdeltype from pg_constraint where conrelid='public.broadcast_v2_channels'::regclass and confrelid='public.competition_tournaments'::regclass")).rows.map(x => x.confdeltype), ['c']);
 assert.deepEqual((await db.query("select confdeltype from pg_constraint where conrelid='public.broadcast_v2_commands'::regclass and confrelid='public.broadcast_v2_channels'::regclass")).rows.map(x => x.confdeltype), ['c']);
 await assert.rejects(db.query('select * from public.broadcast_v2_channels'), /permission denied/);
 assert.equal((await db.query("select has_function_privilege('authenticated','public.broadcast_v2_editing(uuid,uuid)','EXECUTE') ok")).rows[0].ok, false);
 const seriesRoom = (await call('create_room_v2', randomUUID(), 'BO3 fixture', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 const seriesState = () => call('read_room_state_v2', seriesRoom);
 for (let i = 0; i < 9; i++) await call('add_room_player_v2', seriesRoom, (await seriesState()).version, randomUUID(), `BO player ${i}`);
 const seriesChannel = (await call('open_broadcast_v2', seriesRoom, null)).channel.id;
 await call('prepare_game_v2', seriesRoom, (await seriesState()).version, randomUUID());
 const balanceSeries = async () => {
  const state = await seriesState();
  await call('save_preparation_lineup_v2', seriesRoom, state.version, randomUUID(), state.preparation.id,
   state.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random' })));
 };
 await balanceSeries();
 let sState = await seriesState();
 const canceledGame = await call('start_game_v2', seriesRoom, sState.version, randomUUID(), sState.preparation.id);
 await call('cancel_game_v2', seriesRoom, (await seriesState()).version, randomUUID(), canceledGame.game_id);
 let seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.context.gameRef.endsWith(':2'), true);
 assert.equal(seriesEdit.gameNumber, 1);
 const winSeriesGame = async () => {
  const st = await seriesState();
  const started = await call('start_game_v2', seriesRoom, st.version, randomUUID(), st.preparation.id);
  await call('assign_game_v2', seriesRoom, (await seriesState()).version, randomUUID(), started.game_id, 'automatic', null);
  await call('confirm_game_result_v2', seriesRoom, (await seriesState()).version, randomUUID(), started.game_id,
   `BO-${randomUUID()}`, 'a', true);
  return started;
 };
 await winSeriesGame();
 seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.result.status, 'game_won');
 assert.equal(seriesEdit.result.gameNumber, 1);
 await call('prepare_game_v2', seriesRoom, (await seriesState()).version, randomUUID());
 await balanceSeries();
 seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.context.gameRef.endsWith(':3'), true);
 assert.equal(seriesEdit.gameNumber, 2);
 assert.equal(seriesEdit.result.status, 'game_won');
 assert.equal(seriesEdit.result.context.gameRef.endsWith(':2'), true);
 const resultSceneReq = { ...req, scene: 'RESULT_FRAME', context: seriesEdit.result.context };
 const resultScenePreview = await call('preview_broadcast_v2', seriesChannel, resultSceneReq);
 const resultLive = await cmd(seriesChannel, { action: 'PUBLISH', expectedRevision: 0,
  sourceVersion: resultScenePreview.sourceVersion, ...resultSceneReq });
 assert.equal(resultLive.published.stale, null);
 const firstFinishedGame = (await db.query('select id from public.series_games where series_id=$1 and game_no=2',
  [seriesEdit.result.context.gameRef.split(':')[0]])).rows[0].id;
 await as(db, null, 'postgres');
 const originalMatch = (await db.query('select match_id from public.series_games where id=$1', [firstFinishedGame])).rows[0].match_id;
 await db.query('select public.admin_correct_game_match_id($1,$2,$3,$4,$5)',
  [`obs-${randomUUID()}`, firstFinishedGame, originalMatch, `Corrected-${randomUUID()}`, 'Broadcast fixture Match ID correction']);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, null);
 assert.equal(seriesEdit.draft.version, 0);
 assert.equal(seriesEdit.draft.slots.length, 10);
 assert.ok(seriesEdit.draft.slots.every(slot => slot.lane === null && slot.hero === null));
 const nextLineupReq = { ...req, context: seriesEdit.context, scene: 'LINEUP', durationSeconds: 5 };
 const nextLineupPreview = await call('preview_broadcast_v2', seriesChannel, nextLineupReq);
 await assert.rejects(cmd(seriesChannel, { action: 'PUBLISH', expectedRevision: resultLive.channel.revision,
  sourceVersion: nextLineupPreview.sourceVersion, ...nextLineupReq }), /INCOMPLETE_LINEUP/);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, null);
 const gameTwo = await call('start_game_v2', seriesRoom, (await seriesState()).version, randomUUID(), (await seriesState()).preparation.id);
 assert.ok(gameTwo.game_id);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, null);
 // The fixture has no winner correction RPC; simulate an operator correction in the disposable database.
 await as(db, null, 'postgres');
 await db.query('begin');
 await db.query('set local session_replication_role = replica');
 await db.query("update public.series_games set winner='b' where id=$1", [firstFinishedGame]);
 await db.query('commit');
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, 'RESULT');
 await as(db, null, 'postgres');
 await db.query('begin');
 await db.query('set local session_replication_role = replica');
 await db.query("update public.series_games set winner='a' where id=$1", [firstFinishedGame]);
 await db.query('commit');
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, null);
 await call('assign_game_v2', seriesRoom, (await seriesState()).version, randomUUID(), gameTwo.game_id, 'automatic', null);
 await call('confirm_game_result_v2', seriesRoom, (await seriesState()).version, randomUUID(), gameTwo.game_id,
  `BO-${randomUUID()}`, 'a', true);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).published.stale, 'SCORE');
 seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.result.status, 'series_won');
 assert.equal(seriesEdit.teams.a.wins, 2);
 const sidesPreview = await call('preview_broadcast_v2', seriesChannel, { ...req, context: seriesEdit.context, swapSides: true });
 assert.equal(sidesPreview.content.payload.red.wins, 2);
 assert.equal(sidesPreview.content.payload.blue.wins, 0);
 await call('prepare_next_series_v2', seriesRoom, (await seriesState()).version, randomUUID(), true);
 await balanceSeries();
 const secondRound = (await db.query('select current_round_no from public.rooms where id=$1', [seriesRoom])).rows[0].current_round_no;
 await as(db, null, 'postgres');
 await db.query('insert into public.broadcast_v2_drafts(channel_id,actor_id,game_ref,version,slots) values($1,$2,$3,7,$4)',
  [seriesChannel, ids.owner, `${seriesRoom}:r${secondRound - 1}:1`, JSON.stringify([{ memberId: randomUUID(), lane: 'mid', hero: 'Tamyn' }])]);
 await as(db, ids.owner);
 await winSeriesGame();
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).editing.draft.version, 0);
 await as(db, null, 'postgres');
 await db.query('update public.rooms set best_of=5 where id=$1', [seriesRoom]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', seriesChannel, null)).editing.bestOf, 3);
 await call('abort_series_v2', seriesRoom, (await seriesState()).version, randomUUID());
 seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.result.status, 'game_won');
 await call('prepare_next_series_v2', seriesRoom, (await seriesState()).version, randomUUID(), true);
 await balanceSeries();
 const newSeriesGame = await call('start_game_v2', seriesRoom, (await seriesState()).version, randomUUID(), (await seriesState()).preparation.id);
 assert.ok(newSeriesGame.game_id);
 seriesEdit = (await call('read_broadcast_control_v2', seriesChannel, null)).editing;
 assert.equal(seriesEdit.draft.version, 0);
 assert.ok(seriesEdit.draft.slots.every(slot => slot.lane === null && slot.hero === null));
 await call('control_broadcast', room, 'preview', 'wait', 0, null);
 const tournamentRoomA = (await call('create_room_v2', randomUUID(), 'Tournament A', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 const tournamentRoomB = (await call('create_room_v2', randomUUID(), 'Tournament B', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 await as(db, ids.other);
 const tournamentRoomC = (await call('create_room_v2', randomUUID(), 'Tournament A child', 'COMPETITIVE', 3, 'private', 'fun', 'random')).room_id;
 const community = randomUUID(), teamA = randomUUID(), teamB = randomUUID(), tournamentA = randomUUID(), tournamentB = randomUUID();
 await as(db, null, 'postgres');
 await db.query('begin');
 try {
  await db.query("insert into public.communities(id,name,join_mode,owner_id) values($1,'Fixture community','open',$2)", [community, ids.owner]);
  await db.query("insert into public.community_members(community_id,user_id,role) values($1,$2,'owner'),($1,$3,'member')", [community, ids.owner, ids.user]);
  await db.query('insert into public.competition_teams(id,community_id,name,captain_id) values($1,$3,$4,$6),($2,$3,$5,$7)',
   [teamA, teamB, community, 'Current A', 'Current B', ids.owner, ids.user]);
  await db.query('insert into public.competition_team_members(team_id,community_id,account_id) values($1,$3,$4),($2,$3,$5)',
   [teamA, teamB, community, ids.owner, ids.user]);
  await db.query("insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format) values($1,$3,$4,'Cup A','INTERNAL','SE'),($2,$3,$4,'Cup B','INTERNAL','SE')",
   [tournamentA, tournamentB, community, ids.owner]);
  for (const tournament of [tournamentA, tournamentB]) {
   await db.query("insert into public.competition_registrations(tournament_id,team_id,status,team_name,team_logo,submitted_by) values($1,$2,'approved','Snapshot A','',$4),($1,$3,'approved','Snapshot B','',$4)",
    [tournament, teamA, teamB, ids.owner]);
  }
  await db.query("insert into public.competition_matches(tournament_id,node_id,graph_version,team_a,team_b,best_of) values($1,'T2',0,$3,$4,3),($1,'T3',0,$3,$4,3),($2,'T4',0,$3,$4,3)",
   [tournamentA, tournamentB, teamA, teamB]);
  await db.query("update public.rooms set competition_tournament_id=$2,competition_node_id='T2',competition_team_a_id=$3,competition_team_b_id=$4 where id=$1",
   [tournamentRoomA, tournamentA, teamA, teamB]);
  await db.query("update public.rooms set competition_tournament_id=$2,competition_node_id='T4',competition_team_a_id=$3,competition_team_b_id=$4 where id=$1",
   [tournamentRoomB, tournamentB, teamA, teamB]);
  await db.query("update public.rooms set competition_tournament_id=$2,competition_node_id='T3',competition_team_a_id=$3,competition_team_b_id=$4 where id=$1",
   [tournamentRoomC, tournamentA, teamA, teamB]);
  await db.query("update public.competition_matches set room_id=$2 where tournament_id=$1 and node_id='T2'", [tournamentA, tournamentRoomA]);
  await db.query("update public.competition_matches set room_id=$2 where tournament_id=$1 and node_id='T4'", [tournamentB, tournamentRoomB]);
  await db.query("update public.competition_matches set room_id=$2 where tournament_id=$1 and node_id='T3'", [tournamentA, tournamentRoomC]);
  await db.query('commit');
 } catch (error) { await db.query('rollback'); throw error; }
 await as(db, ids.owner);
 await assert.rejects(call('open_broadcast_v2', tournamentRoomA, null), /ROOM_IN_TOURNAMENT/);
 await as(db, ids.other);
 await assert.rejects(call('open_broadcast_v2', tournamentRoomC, null), /ROOM_IN_TOURNAMENT/);
 await assert.rejects(call('open_broadcast_v2', null, tournamentA), /FORBIDDEN/);
 await as(db, ids.owner);
 const cupA = await call('open_broadcast_v2', null, tournamentA);
 const cupB = await call('open_broadcast_v2', null, tournamentB);
 assert.equal(cupA.channel.kind, 'tournament');
 const cupEdit = (await call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomA)).editing;
 assert.equal(cupEdit.roundLabel, 'T2');
 assert.equal(cupEdit.teams.a.label, 'Snapshot A');
 assert.equal(cupEdit.teams.a.wins, 0);
 assert.equal((await call('read_broadcast_control_v2', cupA.channel.id, null)).matches.find(m => m.nodeId === 'T2').teamA, 'Snapshot A');
 await assert.rejects(call('save_broadcast_draft_v2', cupA.channel.id,
  { gameRef: cupEdit.context.gameRef, version: 1000000000, slots: [] }), /INVALID_REQUEST/);
 await assert.rejects(call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomB), /FORBIDDEN/);
 const cupReq = { ...req, context: cupEdit.context };
 const crossReq = { ...req, context: (await call('read_broadcast_control_v2', cupB.channel.id, tournamentRoomB)).editing.context };
 const emptyLineup = await call('preview_broadcast_v2', cupB.channel.id, { ...crossReq, scene: 'LINEUP' });
 await assert.rejects(cmd(cupB.channel.id, { action: 'PUBLISH', expectedRevision: 0,
  sourceVersion: emptyLineup.sourceVersion, ...crossReq, scene: 'LINEUP' }),
  e => e.message === 'INCOMPLETE_LINEUP' && Array.isArray(JSON.parse(e.detail).slots));
 const extraAccounts = Array.from({ length: 8 }, () => randomUUID());
 await as(db, null, 'postgres');
 await db.query('begin');
 try {
  for (let i = 0; i < extraAccounts.length; i++) {
   await db.query('insert into auth.users(id,email) values($1,$2)', [extraAccounts[i], `cup-player-${i}@example.invalid`]);
   await db.query("insert into public.community_members(community_id,user_id,role) values($1,$2,'member')", [community, extraAccounts[i]]);
   await db.query('insert into public.competition_team_members(team_id,community_id,account_id) values($1,$2,$3)',
    [i < 4 ? teamA : teamB, community, extraAccounts[i]]);
  }
  await db.query("update public.competition_tournaments set state='READY',graph=$2,placements=$3 where id=$1",
   [tournamentB, JSON.stringify({ count: 2, final: 'T9', nodes: [{ id: 'T4', sources: [{ kind: 'INITIAL', slot: 1 }, { kind: 'INITIAL', slot: 2 }] }] }),
    JSON.stringify({ 1: teamA, 2: teamB })]);
  await db.query('commit');
 } catch (error) { await db.query('rollback'); throw error; }
 await as(db, ids.owner);
 const matchVersion = async () => (await db.query('select version from public.rooms where id=$1', [tournamentRoomB])).rows[0].version;
 const lineupAction = { type: 'lineup', players: [ids.owner, ...extraAccounts.slice(0, 4)].map((account_id, i) =>
  ({ account_id, side: 'a', slot: i + 1 })).concat([ids.user, ...extraAccounts.slice(4)].map((account_id, i) =>
  ({ account_id, side: 'b', slot: i + 1 }))) };
 await call('command_competition_room', tournamentRoomB, await matchVersion(), randomUUID(), lineupAction);
 const cupPreStart = (await call('read_broadcast_control_v2', cupB.channel.id, tournamentRoomB)).editing;
 const cupPreDraft = await call('save_broadcast_draft_v2', cupB.channel.id,
  { gameRef: cupPreStart.context.gameRef, version: 0, slots: cupPreStart.draft.slots });
 const cupStart1 = await call('command_competition_room', tournamentRoomB, await matchVersion(), randomUUID(), { type: 'start' });
 const cupAfterStart = (await call('read_broadcast_control_v2', cupB.channel.id, tournamentRoomB)).editing;
 assert.equal(cupAfterStart.draft.version, cupPreDraft.version);
 assert.equal(cupAfterStart.members.length, 10);
 assert.deepEqual(cupAfterStart.members, cupPreStart.members);
 const cupGame1 = cupStart1.game_id;
 await call('assign_game_v2', tournamentRoomB, await matchVersion(), randomUUID(), cupGame1, 'automatic', null);
 await call('command_competition_room', tournamentRoomB, await matchVersion(), randomUUID(),
  { type: 'result', game_id: cupGame1, match_id: `Cup-${randomUUID()}`, winner: 'a', confirm: true });
 const cupStart2 = await call('command_competition_room', tournamentRoomB, await matchVersion(), randomUUID(), { type: 'start' });
 assert.ok(cupStart2.game_id);
 const cupForfeit = await call('command_competition_room', tournamentRoomB, await matchVersion(), randomUUID(),
  { type: 'forfeit', loser_team_id: teamA, reason: 'Fixture disqualification', confirm: true });
 assert.ok(cupForfeit.version);
 const realForfeit = (await call('read_broadcast_control_v2', cupB.channel.id, tournamentRoomB)).editing.result;
 assert.equal(realForfeit.gameNumber, null);
 assert.equal(realForfeit.status, 'series_won');
 assert.equal(realForfeit.winner, 'b');
 await assert.rejects(call('preview_broadcast_v2', cupA.channel.id, crossReq), /FORBIDDEN/);
 await assert.rejects(cmd(cupA.channel.id, { action: 'PUBLISH', expectedRevision: 0, sourceVersion: 'bad', ...crossReq }), /FORBIDDEN/);
 assert.equal((await call('preview_broadcast_v2', cupA.channel.id, cupReq)).content.payload.blue.label, 'Snapshot A');
 const cupPreview = await call('preview_broadcast_v2', cupA.channel.id, cupReq);
 const cupLink = await cmd(cupA.channel.id, { action: 'ISSUE_LINK', expectedRevision: cupA.channel.revision });
 let cupPublished = await cmd(cupA.channel.id, { action: 'PUBLISH', expectedRevision: cupLink.channel.revision,
  sourceVersion: cupPreview.sourceVersion, ...cupReq });
 const t3Edit = (await call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomC)).editing;
 const t3Req = { ...req, context: t3Edit.context };
 const t3Preview = await call('preview_broadcast_v2', cupA.channel.id, t3Req);
 const t3Published = await cmd(cupA.channel.id, { action: 'PUBLISH', expectedRevision: cupPublished.channel.revision,
  sourceVersion: t3Preview.sourceVersion, ...t3Req });
 assert.equal(t3Published.channel.grant, cupLink.channel.grant);
 assert.equal((await call('read_broadcast_output_v2', cupLink.channel.grant, -1, null)).presentation.payload.roundLabel, 'T3');
 cupPublished = await cmd(cupA.channel.id, { action: 'PUBLISH', expectedRevision: t3Published.channel.revision,
  sourceVersion: cupPreview.sourceVersion, ...cupReq });
 await as(db, null, 'postgres');
 await db.query("update public.broadcast_v2_channels set presentation=jsonb_set(presentation,'{scene}','\"LINEUP\"'::jsonb) where id=$1", [cupA.channel.id]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomC)).published.replayPresentationId,
  cupPublished.published.presentation.presentationId);
 await as(db, null, 'postgres');
 await db.query("update public.broadcast_v2_channels set presentation=jsonb_set(presentation,'{scene}','\"WAITING\"'::jsonb) where id=$1", [cupA.channel.id]);
 await as(db, ids.owner);
 await as(db, null, 'postgres');
 await db.query("update public.rooms set status='closed',closed_at=clock_timestamp() where id=$1", [tournamentRoomC]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_output_v2', cupLink.channel.grant, -1, null)).presentation.scene, 'WAITING');
 await as(db, null, 'postgres');
 await db.query("update public.competition_matches set score_a=1 where tournament_id=$1 and node_id='T2'", [tournamentA]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', cupA.channel.id, null)).published.stale, 'SCORE');
 await as(db, null, 'postgres');
 await db.query("update public.competition_matches set result_type='FORFEIT',winner_id=$2,finalized_at=clock_timestamp() where tournament_id=$1 and node_id='T2'",
  [tournamentA, teamA]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', cupA.channel.id, null)).published.stale, 'SCORE');
 const forfeitEdit = (await call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomA)).editing;
 assert.equal(forfeitEdit.result.gameNumber, null);
 assert.equal((await call('preview_broadcast_v2', cupA.channel.id, { ...resultReq, context: forfeitEdit.result.context })).content.payload.result.status, 'series_won');
 await as(db, null, 'postgres');
 await db.query('update public.competition_tournaments set graph_version=graph_version+1 where id=$1', [tournamentA]);
 await as(db, ids.owner);
 assert.equal((await call('read_broadcast_control_v2', cupA.channel.id, null)).editing, null);
 await assert.rejects(call('read_broadcast_control_v2', cupA.channel.id, tournamentRoomA), /FORBIDDEN/);
 const cupHidden = await cmd(cupA.channel.id, { action: 'HIDE', expectedRevision: -1 });
 assert.equal(cupHidden.channel.revision, cupPublished.channel.revision + 1);
 const cupRevoked = await cmd(cupA.channel.id, { action: 'REVOKE_LINK', expectedRevision: cupHidden.channel.revision });
 assert.equal(cupRevoked.channel.grant, null);
 const cupEnded = await cmd(cupA.channel.id, { action: 'END', expectedRevision: cupRevoked.channel.revision });
 assert.equal((await cmd(cupA.channel.id, { action: 'REOPEN', expectedRevision: cupEnded.channel.revision })).channel.status, 'active');
 let rateLimited = false;
 for (let i = 0; i < 40; i++) {
  const current = await call('read_broadcast_control_v2', id, null);
  try { await cmd(id, { action: 'ISSUE_LINK', expectedRevision: current.channel.revision }); }
  catch (error) { assert.match(error.message, /RATE_LIMITED/); rateLimited = true; break; }
 }
 assert.equal(rateLimited, true);
 assert.equal((await cmd(id, { action: 'HIDE', expectedRevision: -1 })).channel.status, 'active');
 await as(db, null, 'postgres');
 const journal = (await db.query('select request::text body from public.broadcast_v2_commands where channel_id=$1', [id])).rows;
 assert.equal(journal.some(row => row.body.includes(cupLink.channel.grant)), false);
 await as(db, ids.owner);
 const cutoutState = await call('read_broadcast_control_v2', waitingChannel.id, null);
 const cutoutReq = { ...req, context: cutoutState.editing.context,
  scene: 'DRAFT_FRAME', layoutProfile: 'cutout-16x9' };
 const cutoutPreview = await call('preview_broadcast_v2', waitingChannel.id, cutoutReq);
 assert.equal(cutoutPreview.content.payload.layoutProfile, 'cutout-16x9');
 const cutoutLink = await cmd(waitingChannel.id, { action: 'ISSUE_LINK', expectedRevision: cutoutState.channel.revision });
 const cutoutPublished = await cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: cutoutLink.channel.revision,
  sourceVersion: cutoutPreview.sourceVersion, ...cutoutReq });
 assert.equal(cutoutPublished.published.presentation.payload.layoutProfile, 'cutout-16x9');
 const cutoutOutput = await call('read_broadcast_output_v2', cutoutLink.channel.grant, -1, null);
 assert.equal(cutoutOutput.presentation.payload.layoutProfile, 'cutout-16x9');
 assert.equal((await call('preview_broadcast_v2', waitingChannel.id,
  { ...cutoutReq, scene: 'WAITING' })).content.scene, 'WAITING');
 const inGameReq = { ...cutoutReq, scene: 'IN_GAME' };
 const inGamePreview = await call('preview_broadcast_v2', waitingChannel.id, inGameReq);
 assert.deepEqual(Object.keys(inGamePreview.content.payload).sort(),
  ['bestOf', 'blue', 'eventLabel', 'gameNumber', 'red', 'roundLabel']);
 const inGamePublished = await cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: cutoutPublished.channel.revision,
  sourceVersion: inGamePreview.sourceVersion, ...inGameReq });
 assert.equal(inGamePublished.published.presentation.scene, 'IN_GAME');
 assert.equal(inGamePublished.published.presentation.expiresAt, null);
 assert.equal(inGamePublished.published.stale, null);
 await assert.rejects(call('preview_broadcast_v2', waitingChannel.id,
  { ...cutoutReq, scene: 'RESULT_FRAME' }), /INVALID_REQUEST/);
 await assert.rejects(cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: inGamePublished.channel.revision,
  sourceVersion: cutoutPreview.sourceVersion, ...cutoutReq, scene: 'RESULT_FRAME' }), /INVALID_REQUEST/);
 await assert.rejects(call('preview_broadcast_v2', waitingChannel.id,
  { ...cutoutReq, layoutProfile: 'unknown-16x9' }), /INVALID_REQUEST/);
 const setObs = async on => {
  await as(db, null, 'postgres');
  await db.query(`select public.commit_app_config($1,'settings',version,value||jsonb_build_object('obs',$2::boolean),'Kiểm thử công tắc OBS',null)
   from public.app_settings where key='settings'`, [ids.super, on]);
  await as(db, ids.owner);
 };
 const linkedForSwitch = await cmd(waitingChannel.id, { action: 'ISSUE_LINK', expectedRevision: inGamePublished.channel.revision });
 const publishInGame = async revision => cmd(waitingChannel.id, { action: 'PUBLISH', expectedRevision: revision,
  sourceVersion: (await call('preview_broadcast_v2', waitingChannel.id, inGameReq)).sourceVersion, ...inGameReq });
 const onAir = await publishInGame(linkedForSwitch.channel.revision);
 const overlay = known => call('read_broadcast_output_v2', onAir.channel.grant, known, null);
 assert.equal((await overlay(onAir.channel.revision)).status, 'unchanged');
 await setObs(false);
 const dark = await overlay(onAir.channel.revision);
 assert.equal(dark.status, 'ok');
 assert.equal(dark.presentation, null);
 assert.equal(dark.revision, onAir.channel.revision + 1);
 await assert.rejects(publishInGame(dark.revision), /FEATURE_OFF/);
 const hiddenWhileOff = await cmd(waitingChannel.id, { action: 'HIDE' });
 assert.equal(hiddenWhileOff.channel.revision, dark.revision + 1);
 await setObs(true);
 assert.equal((await overlay(null)).presentation, null);
 assert.equal((await publishInGame(hiddenWhileOff.channel.revision)).published.presentation.scene, 'IN_GAME');
 await as(db, ids.user);
 await assert.rejects(call('open_broadcast_v2', null, tournamentA), /FORBIDDEN/);
 await as(db, ids.owner);
 await as(db, ids.user);
 await assert.rejects(call('read_broadcast_control_v2', id, null), /FORBIDDEN|organizer|owner/i);
 await as(db, null, 'anon');
 await assert.rejects(call('open_broadcast_v2', room, null), /permission denied/i);
 console.log('PASS: broadcast v2 room and tournament control, lineup, result, grant, ACK, concurrency and role checks');
} finally { await cluster.stop(); }
