import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const eq = (a, b, message) => { assert.deepEqual(a, b, message); checks++; };
const code = c => e => { assert.equal(e.message, c); return true; };
const reject = async (work, pattern) => { await assert.rejects(work, typeof pattern === 'string' ? code(pattern) : pattern); checks++; };
const call = async (client, name, args) => {
 const entries = Object.entries(args);
 if (!/^[a-z_0-9]+$/.test(name) || entries.some(([key]) => !/^p_[a-z_]+$/.test(key))) throw Error('Unsafe fixture identifier');
 return (await client.query(`select public.${name}(${entries.map(([key], i) => `${key}=>$${i+1}`).join(',')}) value`,
  entries.map(([, value]) => value && typeof value === 'object' ? JSON.stringify(value) : value))).rows[0].value;
};
const rpc = (name, args = {}) => call(db, name, args);
const read = id => rpc('read_community', { p_community_id: id });
const ver = async id => (await read(id)).version;
const act = async (id, action, commandId = randomUUID(), version) =>
 rpc('command_community', { p_community_id: id, p_expected_version: version ?? await ver(id), p_command_id: commandId, p_action: action });
const settings = (name, join_mode = 'open', moderated = false) => ({ name, description: `Mô tả ${name}`, rules: 'Fair play', join_mode, moderated });
const roomState = room => rpc('read_room_state_v2', { p_room_id: room });
const roomCmd = async (name, room, extra = {}) => rpc(name, { p_room_id: room, p_version: (await roomState(room)).version, p_command_id: randomUUID(), ...extra });
const inMinutes = m => new Date(Date.now() + m * 60_000).toISOString();
const month = d => new Date(d).toLocaleString('sv-SE', { timeZone: 'Asia/Ho_Chi_Minh' }).slice(0, 7);
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms']) await db.query(migration(name));
 // Fourteen plain accounts (platform role 'user'); P1 is the plain event host.
 const P = [];
 for (let i = 1; i <= 14; i++) {
  const id = randomUUID(); P.push(id);
  await db.query("insert into auth.users(id,email,raw_user_meta_data) values($1,$2,$3)",
   [id, `p${i}@example.invalid`, { display_name: `Player ${String(i).padStart(2, '0')}`, ingame_name: `ign${i}` }]);
 }
 await db.query("update public.game_profiles set current_rank='Cao Thủ',main_roles=array['Rừng','Tà Thần'] where user_id=$1", [P[0]]);
 const A = ids.user; // Community owner, promoted to platform admin below

 // Tables are RPC-only.
 const tables = (await db.query(`select c.relname,c.relrowsecurity,
  has_table_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,DELETE') a, has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE') g
  from pg_class c where c.relnamespace='public'::regnamespace and c.relkind='r' and c.relname like 'communit%'`)).rows;
 eq(tables.length, 11);
 eq(tables.every(t => t.relrowsecurity && !t.a && !t.g), true, 'RLS on, no client table privileges');

 // create_community: approved organizers only, id = command id, replay, one owned Community, validation.
 const promote = async id => {
  await as(db, null, 'postgres');
  await db.query("select public.assign_platform_role($1,'admin','local fixture','disposable test only')", [id]);
 };
 await as(db, A);
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội A') }), 'not_organizer');
 await promote(A); await promote(ids.other);
 await as(db, A);
 const createId = randomUUID();
 const cid = await rpc('create_community', { p_command_id: createId, p_settings: settings('Hội A') });
 eq(cid, createId);
 eq(await rpc('create_community', { p_command_id: createId, p_settings: settings('Hội A') }), createId, 'replay');
 await reject(rpc('create_community', { p_command_id: createId, p_settings: settings('Hội khác') }), 'command_mismatch');
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội A2') }), 'already_owner');
 await as(db, ids.other);
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('x'.repeat(81)) }), 'invalid_input');
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: { ...settings('Hội B'), join_mode: 'public' } }), 'invalid_input');
 const cidB = await rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội B', 'invite') });
 await as(db, null, 'anon');
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội C') }), /permission denied/);
 await reject(act(cid, { type: 'join' }), /permission denied/);
 let list = await rpc('list_communities');
 eq(list.map(c => [c.name, c.my_role, c.my_request, c.my_invite_id, c.member_count, c.owner_id, c.owner_name, c.open_room_id]),
  [['Hội A', null, null, null, 1, A, 'user', null], ['Hội B', null, null, null, 1, ids.other, 'other', null]]);
 await reject(db.query('select * from public.communities'), /permission denied/);
 await as(db, ids.user, 'authenticated', true);
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội Anon') }), 'not_authenticated');
 await as(db, A);
 let snap = await read(cid);
 eq([snap.my_role, snap.version, snap.rules, snap.moderated, snap.join_mode, snap.members.map(m => [m.user_id, m.role, m.tier])],
  [ 'owner', 1, 'Fair play', false, 'open', [[A, 'owner', null]]]);
 await reject(db.query('select * from public.community_members'), /permission denied/);

 // join (open), stale version, idempotent command id.
 for (const p of P.slice(0, 12)) { await as(db, p); await act(cid, { type: 'join' }); }
 await as(db, P[12]);
 const v = await ver(cid);
 const joinId = randomUUID();
 await act(cid, { type: 'join' }, joinId, v);
 eq(await ver(cid), v + 1);
 await act(cid, { type: 'join' }, joinId, v);
 eq(await ver(cid), v + 1, 'replay changes nothing');
 await reject(act(cid, { type: 'leave' }, joinId, v), 'command_mismatch');
 await reject(act(cid, { type: 'leave' }, randomUUID(), v), 'stale_version');
 await reject(act(cid, { type: 'join' }), 'already_member');
 await reject(act(cid, { type: 'fly' }), 'invalid_input');
 await act(cid, { type: 'leave' });
 eq((await read(cid)).my_role, null);
 snap = await read(cid);
 eq((await read(cid)).members.length, 0, 'non-member sees no members');

 // join modes, requests, invites.
 await as(db, A);
 await act(cid, { type: 'update_settings', settings: settings('Hội A', 'approval', true) });
 await as(db, P[0]);
 await reject(act(cid, { type: 'update_settings', settings: settings('Hội X') }), 'not_manager');
 await as(db, P[12]);
 await reject(act(cid, { type: 'join' }), 'join_mode');
 await act(cid, { type: 'request' });
 await reject(act(cid, { type: 'request' }), 'already_requested');
 eq((await read(cid)).my_request, 'pending');
 await as(db, P[0]);
 eq((await read(cid)).requests, [], 'plain members do not see requests');
 await reject(act(cid, { type: 'decide_request', request_id: randomUUID(), approve: true }), 'not_manager');
 await as(db, A);
 snap = await read(cid);
 eq(snap.requests.map(r => [r.user_id, r.display_name, r.handle]), [[P[12], 'Player 13', 'ign13']]);
 await act(cid, { type: 'decide_request', request_id: snap.requests[0].id, approve: false });
 await as(db, P[12]);
 eq((await read(cid)).my_request, 'rejected');
 eq((await rpc('list_communities')).find(c => c.id === cid).my_request, 'rejected');
 await act(cid, { type: 'request' });
 eq((await read(cid)).my_request, 'pending', 're-request after rejection');
 await act(cid, { type: 'cancel_request' });
 eq((await read(cid)).my_request, null);
 await reject(act(cid, { type: 'cancel_request' }), 'not_found');
 await act(cid, { type: 'request' });
 await as(db, A);
 await act(cid, { type: 'decide_request', request_id: (await read(cid)).requests[0].id, approve: true });
 eq((await read(cid)).members.some(m => m.user_id === P[12]), true);
 // Invite works in approval mode; revoke; decline.
 await reject(rpc('search_invitable_users', { p_community_id: cid, p_query: '' }), 'invalid_input');
 const found = await rpc('search_invitable_users', { p_community_id: cid, p_query: ' PLAYER ' });
 eq(found.map(p => p.user_id), [P[13]], 'members are excluded');
 eq(found[0], { user_id: P[13], display_name: 'Player 14', handle: 'ign14', rank: 'Unranked', lane: null });
 eq((await rpc('search_invitable_users', { p_community_id: cid, p_query: 'e' })).length <= 10, true);
 await act(cid, { type: 'invite', user_id: P[13] });
 await reject(act(cid, { type: 'invite', user_id: P[13] }), 'already_invited');
 await reject(act(cid, { type: 'invite', user_id: P[0] }), 'already_member');
 snap = await read(cid);
 eq(snap.invites.map(i => [i.user_id, i.invited_by]), [[P[13], A]]);
 await act(cid, { type: 'revoke_invite', invite_id: snap.invites[0].id });
 await as(db, P[13]);
 eq((await read(cid)).my_invite_id, null);
 await reject(act(cid, { type: 'respond_invite', invite_id: snap.invites[0].id, accept: true }), 'not_found');
 await as(db, A);
 await act(cid, { type: 'invite', user_id: P[13] });
 await as(db, P[13]);
 const inviteId = (await read(cid)).my_invite_id;
 eq(typeof inviteId, 'string');
 await act(cid, { type: 'respond_invite', invite_id: inviteId, accept: true });
 eq((await read(cid)).my_role, 'member', 'invite admits in approval mode');
 await as(db, A);
 await rpc('search_invitable_users', { p_community_id: cid, p_query: 'other' }).then(r => eq(r.map(p => p.user_id), [ids.other]));
 await act(cid, { type: 'invite', user_id: ids.other });
 await as(db, ids.other);
 await act(cid, { type: 'respond_invite', invite_id: (await read(cid)).my_invite_id, accept: true });
 await reject(rpc('search_invitable_users', { p_community_id: cid, p_query: 'P' }), 'not_manager');
 // Invite-only mode rejects requests and joins.
 await as(db, A);
 await reject(act(cidB, { type: 'request' }), 'join_mode');
 await reject(act(cidB, { type: 'join' }), 'join_mode');

 // Roles, tiers, kick, transfer, leave.
 await as(db, ids.other);
 await reject(act(cid, { type: 'set_role', user_id: P[1], role: 'admin' }), 'not_owner');
 await as(db, A);
 await act(cid, { type: 'set_role', user_id: ids.other, role: 'admin' });
 await act(cid, { type: 'set_role', user_id: P[1], role: 'admin' });
 await reject(act(cid, { type: 'set_role', user_id: P[1], role: 'owner' }), 'invalid_input');
 await reject(act(cid, { type: 'set_role', user_id: A, role: 'member' }), 'cannot_target_owner');
 await reject(act(cid, { type: 'leave' }), 'owner_must_transfer');
 await as(db, ids.other);
 await act(cid, { type: 'set_tier', user_id: P[0], tier: 2 });
 await reject(act(cid, { type: 'set_tier', user_id: P[0], tier: 6 }), 'invalid_input');
 await reject(act(cid, { type: 'kick', user_id: P[1] }), 'not_owner', 'admins kick plain members only');
 await reject(act(cid, { type: 'kick', user_id: A }), 'cannot_target_owner');
 await reject(act(cid, { type: 'kick', user_id: randomUUID() }), 'target_not_member');
 await act(cid, { type: 'kick', user_id: P[11] });
 await as(db, P[2]);
 await reject(act(cid, { type: 'kick', user_id: P[3] }), 'not_manager');
 await reject(act(cid, { type: 'set_tier', user_id: P[3], tier: 1 }), 'not_manager');
 await as(db, A);
 snap = await read(cid);
 eq(snap.members.slice(0, 3).map(m => [m.user_id, m.role]), [[A, 'owner'], [P[1], 'admin'], [ids.other, 'admin']]);
 eq(snap.members.find(m => m.user_id === P[0]), { user_id: P[0], display_name: 'Player 01', handle: 'ign1', rank: 'Cao Thủ', lane: 'Rừng',
  role: 'member', tier: 2, joined_at: snap.members.find(m => m.user_id === P[0]).joined_at });
 eq(snap.members.some(m => m.user_id === P[11]), false);
 await reject(act(cid, { type: 'transfer_owner', user_id: ids.other }), 'already_owner');
 await act(cid, { type: 'set_role', user_id: P[1], role: 'member' });

 // Posts: moderation, announcements, likes, comments, reports.
 await as(db, P[2]);
 await act(cid, { type: 'create_post', body: 'Tối nay ai đi?', announcement: false });
 await reject(act(cid, { type: 'create_post', body: 'Thông báo', announcement: true }), 'not_manager');
 await reject(act(cid, { type: 'create_post', body: 'x'.repeat(2001), announcement: false }), 'invalid_input');
 let posts = (await read(cid)).posts;
 eq(posts.map(p => [p.body, p.status, p.pinned]), [['Tối nay ai đi?', 'pending', false]], 'author sees own pending post');
 const pending = posts[0].id;
 await as(db, P[3]);
 eq((await read(cid)).posts, [], 'other members do not see pending posts');
 await reject(act(cid, { type: 'like_post', post_id: pending, like: true }), 'not_found');
 await reject(act(cid, { type: 'moderate_post', post_id: pending, op: 'approve' }), 'not_manager');
 await as(db, ids.other);
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'approve' });
 await reject(act(cid, { type: 'moderate_post', post_id: pending, op: 'approve' }), 'invalid_state');
 await act(cid, { type: 'create_post', body: 'Lịch tuần này', announcement: true });
 await as(db, P[3]);
 posts = (await read(cid)).posts;
 eq(posts.map(p => [p.body, p.announcement, p.pinned, p.status]), [['Lịch tuần này', true, true, 'published'], ['Tối nay ai đi?', false, false, 'published']]);
 await act(cid, { type: 'like_post', post_id: pending, like: true });
 await act(cid, { type: 'like_post', post_id: pending, like: true });
 await act(cid, { type: 'comment', post_id: pending, body: 'Mình đi' });
 await reject(act(cid, { type: 'comment', post_id: pending, body: 'x'.repeat(501) }), 'invalid_input');
 await act(cid, { type: 'report_post', post_id: pending, reason: 'Spam' });
 await reject(act(cid, { type: 'report_post', post_id: pending, reason: 'x'.repeat(201) }), 'invalid_input');
 await as(db, P[4]);
 await act(cid, { type: 'report_post', post_id: pending, reason: 'Lạc đề' });
 let post = (await read(cid)).posts.find(p => p.id === pending);
 eq([post.like_count, post.liked_by_me, post.comments.map(c => [c.author_id, c.body]), post.reports],
  [1, false, [[P[3], 'Mình đi']], [{ user_id: P[4], reason: 'Lạc đề' }]], 'members see only their own report');
 const commentId = post.comments[0].id;
 await reject(act(cid, { type: 'delete_comment', post_id: pending, comment_id: commentId }), 'not_manager');
 await as(db, P[3]);
 post = (await read(cid)).posts.find(p => p.id === pending);
 eq([post.like_count, post.liked_by_me], [1, true]);
 await act(cid, { type: 'like_post', post_id: pending, like: false });
 await act(cid, { type: 'delete_comment', post_id: pending, comment_id: commentId });
 await as(db, A);
 post = (await read(cid)).posts.find(p => p.id === pending);
 eq([post.like_count, post.comments, post.reports.map(r => r.user_id).sort()], [0, [], [P[3], P[4]].sort()]);
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'dismiss_reports' });
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'hide' });
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'pin' });
 post = (await read(cid)).posts.find(p => p.id === pending);
 eq([post.reports, post.status, post.pinned], [[], 'hidden', true]);
 await as(db, P[2]);
 eq((await read(cid)).posts.some(p => p.id === pending), false, 'hidden posts: managers only, not even the author');
 await as(db, A);
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'unhide' });
 await act(cid, { type: 'moderate_post', post_id: pending, op: 'delete' });
 await reject(act(cid, { type: 'moderate_post', post_id: pending, op: 'pin' }), 'not_found');
 await reject(act(cid, { type: 'moderate_post', post_id: (await read(cid)).posts[0].id, op: 'explode' }), 'invalid_input');
 await act(cid, { type: 'create_post', body: 'Chủ đăng không cần duyệt', announcement: false });
 eq((await read(cid)).posts.find(p => p.body === 'Chủ đăng không cần duyệt').status, 'published');

 // Events and RSVP order.
 const event = (name, starts_at, format = 'bo3', host_id = P[0], recurring = false) => ({ name, starts_at, format, host_id, note: 'Đúng giờ', recurring });
 await as(db, P[0]);
 await reject(act(cid, { type: 'create_event', event: event('Kèo tối', inMinutes(120)) }), 'not_manager');
 await as(db, A);
 await reject(act(cid, { type: 'create_event', event: event('Kèo tối', inMinutes(120), 'bo2') }), 'invalid_input');
 await reject(act(cid, { type: 'create_event', event: event('Kèo tối', 'not a date') }), 'invalid_input');
 await reject(act(cid, { type: 'create_event', event: event('Kèo tối', inMinutes(120), 'bo3', P[11]) }), 'target_not_member');
 const startsAt = inMinutes(120);
 await act(cid, { type: 'create_event', event: event('Kèo tối', startsAt, 'bo3', P[0], true) });
 await act(cid, { type: 'create_event', event: event('Kèo nhanh', inMinutes(10), 'single', P[1]) });
 await act(cid, { type: 'create_event', event: event('Kèo hủy', inMinutes(60)) });
 snap = await read(cid);
 const ev = snap.events.find(e => e.name === 'Kèo tối'), quick = snap.events.find(e => e.name === 'Kèo nhanh');
 const dropped = snap.events.find(e => e.name === 'Kèo hủy');
 eq([ev.status, ev.format, ev.host_id, ev.recurring, ev.room_id, ev.going, ev.reserve, ev.note], ['scheduled', 'bo3', P[0], true, null, [], [], 'Đúng giờ']);
 await act(cid, { type: 'cancel_event', event_id: dropped.id });
 await reject(act(cid, { type: 'rsvp', event_id: dropped.id, kind: 'going' }), 'event_closed');
 eq((await read(cid)).events.find(e => e.id === dropped.id).status, 'cancelled');
 await act(cid, { type: 'update_event', event_id: ev.id, event: { ...event('Kèo tối T5', startsAt, 'bo3', P[0], true) } });
 // RSVPs: P3..P12 going, P1 (the host) going, P13 reserve, P2 going→reserve re-registers at the back.
 const rsvp = async (user, event_id, kind) => { await as(db, user); await act(cid, { type: 'rsvp', event_id, kind }); };
 await rsvp(P[1], ev.id, 'going');
 for (const p of P.slice(2, 11)) await rsvp(p, ev.id, 'going');
 await rsvp(P[0], ev.id, 'going');
 await rsvp(P[13], ev.id, 'going');
 await rsvp(P[12], ev.id, 'reserve');
 await rsvp(P[1], ev.id, 'reserve');
 await rsvp(P[13], ev.id, 'none');
 await rsvp(P[13], ev.id, 'going');
 await as(db, P[0]);
 await reject(act(cid, { type: 'rsvp', event_id: ev.id, kind: 'maybe' }), 'invalid_input');
 snap = await read(cid);
 const going = [...P.slice(2, 11), P[0], P[13]], reserve = [P[12], P[1]];
 eq([snap.events.find(e => e.id === ev.id).going, snap.events.find(e => e.id === ev.id).reserve, snap.events.find(e => e.id === ev.id).name],
  [going, reserve, 'Kèo tối T5']);
 eq(snap.events_this_month, [startsAt, inMinutes(10)].filter(d => month(d) === month(new Date())).length);
 eq(snap.people.some(p => p.user_id === P[13] && p.display_name === 'Player 14'), true);
 // Outsiders: summary, rules, owner, the next scheduled event only, no RSVP lists.
 await as(db, P[11]);
 snap = await read(cid);
 eq([snap.my_role, snap.rules, snap.owner_id, snap.members, snap.posts, snap.sessions, snap.requests, snap.invites],
  [null, 'Fair play', A, [], [], [], [], []]);
 eq(snap.events.map(e => [e.id, e.going, e.reserve]), [[quick.id, [], []]]);
 eq(snap.people.map(p => p.user_id).sort(), [A, P[1]].sort());
 await reject(act(cid, { type: 'rsvp', event_id: ev.id, kind: 'going' }), 'not_member');
 await as(db, null, 'anon');
 eq((await read(cid)).events.length, 1);
 await reject(read(randomUUID()), 'not_found');

 // open_event_room permissions and timing.
 await as(db, P[11]);
 await reject(rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() }), 'not_member');
 await as(db, P[1]); // RSVP'd (reserve), 2 hours early
 await reject(rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() }), 'too_early');
 await as(db, P[0]); // event host, plain account, 2 hours early
 await reject(rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() }), 'too_early');
 await as(db, P[2]);
 await reject(rpc('open_event_room', { p_event_id: quick.id, p_command_id: randomUUID() }), 'not_registered');
 await reject(rpc('open_event_room', { p_event_id: dropped.id, p_command_id: randomUUID() }), 'not_registered');
 await as(db, A);
 await reject(rpc('open_event_room', { p_event_id: dropped.id, p_command_id: randomUUID() }), 'event_closed');
 await reject(rpc('open_event_room', { p_event_id: randomUUID(), p_command_id: randomUUID() }), 'not_found');
 // Owner opens any time ("Chơi ngay").
 const vBefore = await ver(cid);
 const room = await rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() });
 eq(await rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() }), room, 'repeat returns the same Room');
 await as(db, P[1]);
 eq(await rpc('open_event_room', { p_event_id: ev.id, p_command_id: randomUUID() }), room, 'RSVP member gets the open Room');
 eq(await ver(cid), vBefore + 1);
 snap = await read(cid);
 const opened = snap.events.find(e => e.id === ev.id);
 eq([opened.room_id, opened.status, snap.open_room_id], [room, 'scheduled', room]);
 // Recurring: next week's event with the same fields and no RSVPs.
 const next = snap.events.find(e => e.id !== ev.id && e.name === 'Kèo tối T5');
 eq([new Date(next.starts_at).getTime() - new Date(startsAt).getTime(), next.format, next.host_id, next.note, next.recurring, next.going, next.reserve, next.room_id],
  [7 * 86_400_000, 'bo3', P[0], 'Đúng giờ', true, [], [], null]);
 await reject(act(cid, { type: 'rsvp', event_id: ev.id, kind: 'none' }), 'event_closed');
 await as(db, A);
 await reject(act(cid, { type: 'update_event', event_id: ev.id, event: event('Đổi', startsAt) }), 'event_closed');
 await as(db, P[0]);
 let s = await roomState(room);
 eq([s.room.host_user_id, s.room.room_mode, s.room.best_of, s.room.visibility, s.room.play_style, s.room.allocation_mode, s.room.community_event_id, s.room.phase_v2, s.room.room_name],
  [P[0], 'COMPETITIVE', 3, 'private', 'fun', 'tier', ev.id, 'OPEN', 'Kèo tối T5']);
 const memberUser = id => s.members.find(m => m.id === id).user_id;
 eq(s.queue.map(q => memberUser(q.member_id)), [P[0], ...going.filter(u => u !== P[0]), ...reserve], 'host, then going, then reserve');
 eq(s.members.find(m => m.user_id === P[0]).display_name, 'Player 01');

 // The plain event host runs Host commands: prepare, lineup, start, confirm, cancel, close.
 const lineup = async () => {
  const st = await roomState(room);
  return roomCmd('save_preparation_lineup_v2', room, { p_preparation_id: st.preparation.id,
   p_players: st.currentPlayers.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'tier', skill_value: 'T1', skill_score: 10 })) });
 };
 const startGame = async () => (await roomCmd('start_game_v2', room, { p_preparation_id: (await roomState(room)).preparation.id })).game_id;
 await roomCmd('prepare_game_v2', room);
 s = await roomState(room);
 eq(s.currentPlayers.map(p => memberUser(p.member_id)), [P[0], ...going.filter(u => u !== P[0])].slice(0, 10), 'first ten play Game 1');
 await lineup();
 const g1 = await startGame();
 await roomCmd('confirm_game_result_v2', room, { p_game_id: g1, p_match_id: '', p_winner: 'a', p_confirm: true });
 snap = await (async () => { await as(db, P[5]); const r = await read(cid); await as(db, P[0]); return r; })();
 eq(snap.sessions.map(x => [x.event_id, x.room_id, x.format, x.games.length]), [[ev.id, room, 'bo3', 1]], 'confirmed Games show before the Room closes');
 await roomCmd('prepare_game_v2', room);
 const g2 = await startGame();
 await roomCmd('cancel_game_v2', room, { p_game_id: g2 });
 const g3 = await startGame();
 await roomCmd('confirm_game_result_v2', room, { p_game_id: g3, p_match_id: 'AOV-3', p_winner: 'b', p_confirm: true });
 await roomCmd('prepare_game_v2', room);
 const g4 = await startGame();
 await roomCmd('confirm_game_result_v2', room, { p_game_id: g4, p_match_id: 'AOV-4', p_winner: 'a', p_confirm: true });
 eq((await roomState(room)).room.phase_v2, 'SERIES_COMPLETE');
 await roomCmd('close_room_v2', room);
 await as(db, P[5]);
 snap = await read(cid);
 const finished = snap.events.find(e => e.id === ev.id);
 eq([finished.status, snap.open_room_id], ['finished', null]);
 const blue = [P[0], ...going.filter(u => u !== P[0])].slice(0, 5), red = [P[0], ...going.filter(u => u !== P[0])].slice(5, 10);
 eq(snap.sessions.map(x => [x.event_id, x.name, x.format, x.games]), [[ev.id, 'Kèo tối T5', 'bo3', [
  { game_no: 1, winner: 'blue', blue, red }, { game_no: 2, winner: 'red', blue, red }, { game_no: 3, winner: 'blue', blue, red }]]],
  'cancelled Game skipped, numbered 1..n, account user ids only');
 eq(typeof snap.sessions[0].played_at, 'string');

 // Plain accounts still cannot create or command normal Rooms.
 await as(db, P[0]);
 await reject(rpc('create_room_v2', { p_command_id: randomUUID(), p_name: 'Phòng thường', p_room_mode: 'NORMAL', p_best_of: null }), /organizer role required/);
 await as(db, null, 'postgres');
 const normal = randomUUID();
 await db.query(`insert into public.rooms(id,host_user_id,invite_code,room_name,visibility,play_style,allocation_mode,room_mode,lifecycle_contract_version,phase_v2)
  values($1,$2,encode(extensions.gen_random_bytes(18),'hex'),'Phòng thường','private','fun','random','NORMAL',2,'OPEN')`, [normal, P[0]]);
 await as(db, P[0]);
 await reject(rpc('add_room_player_v2', { p_room_id: normal, p_version: 0, p_command_id: randomUUID(), p_display_name: 'X' }), /organizer role required/);
 await reject(rpc('set_room_visibility_v2', { p_room_id: normal, p_version: 0, p_command_id: randomUUID(), p_visibility: 'public' }), /organizer role required/);
 // Another plain account cannot command the event Room it does not host.
 await as(db, P[1]);
 await reject(rpc('add_room_player_v2', { p_room_id: room, p_version: 0, p_command_id: randomUUID(), p_display_name: 'X' }), /organizer role required/);

 // Two RSVP'd members inside the 15-minute window race: both get the same Room (row lock).
 await rsvp(P[2], quick.id, 'going');
 await rsvp(P[3], quick.id, 'reserve');
 const [c1, c2] = [await cluster.connect(), await cluster.connect()];
 await as(c1, P[2]); await as(c2, P[3]);
 await c1.query('begin');
 const first = await call(c1, 'open_event_room', { p_event_id: quick.id, p_command_id: randomUUID() });
 const second = call(c2, 'open_event_room', { p_event_id: quick.id, p_command_id: randomUUID() });
 await new Promise(ok => setTimeout(ok, 300));
 await c1.query('commit');
 eq(await second, first, 'concurrent callers share one Room');
 await as(db, P[1]); // quick event host, plain account
 s = await roomState(first);
 eq([s.room.host_user_id, s.room.room_mode, s.room.best_of, s.queue.map(q => s.members.find(m => m.id === q.member_id).user_id)],
  [P[1], 'NORMAL', null, [P[1], P[2], P[3]]]);
 await roomCmd('add_room_player_v2', first, { p_display_name: 'Khách' });
 eq((await roomState(first)).members.length, 4, 'plain quick-event host adds a guest');

 // Transfer, leave, delete.
 await as(db, A);
 await reject(act(cid, { type: 'transfer_owner', user_id: P[11] }), 'target_not_member');
 await act(cid, { type: 'transfer_owner', user_id: P[13] });
 snap = await read(cid);
 eq([snap.owner_id, snap.my_role, snap.members[0].user_id], [P[13], 'admin', P[13]]);
 await reject(act(cid, { type: 'delete_community', confirm_name: 'Hội A' }), 'not_owner');
 await act(cid, { type: 'leave' });
 eq((await read(cid)).my_role, null);
 const again = await rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội A mới') });
 eq((await read(again)).my_role, 'owner', 'after transfer the old owner may own a new Community');
 await as(db, P[13]);
 await reject(act(cid, { type: 'delete_community', confirm_name: 'Hội a' }), 'invalid_input');
 await act(cid, { type: 'delete_community', confirm_name: 'Hội A' });
 await reject(read(cid), 'not_found');
 await reject(act(cid, { type: 'join' }), 'not_found');
 eq((await rpc('list_communities')).map(c => c.name), ['Hội B', 'Hội A mới']);
 await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội của P14') }), 'not_organizer');
 await promote(P[13]); await as(db, P[13]);
 eq(typeof await rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội của P14') }), 'string', 'deleted Community frees the owner slot');
 console.log(`PASS: ${checks} community assertions (create, list/read visibility, join modes, requests, invites, roles, tiers, kick, transfer, posts, moderation, events, RSVP order, open_event_room, plain event host, sessions, delete).`);
} finally { await cluster.stop(); }
