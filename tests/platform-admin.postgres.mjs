// Disposable native PostgreSQL only: npm run test:platform-admin
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';
const cluster = await startLocalPostgres();
const db = cluster.db;
let checks = 0;
const eq = (a, b, m) => { assert.deepEqual(a, b, m); checks++; };
const ok = (v, m) => { assert.ok(v, m); checks++; };
const reject = async (work, expected) => { await assert.rejects(work, e => {
 if (expected instanceof RegExp) assert.match(e.message, expected); else assert.equal(e.message, expected); return true; }); checks++; };
const callOn = async (client, name, args = {}) => {
 const entries = Object.entries(args);
 if (!/^[a-z_0-9]+$/.test(name) || entries.some(([k]) => !/^(p_[a-z_0-9]+|new_game_uid)$/.test(k))) throw Error('Unsafe fixture identifier');
 return (await client.query(`select public.${name}(${entries.map(([k], i) => `${k}=>$${i + 1}`).join(',')}) value`,
  entries.map(([k, v]) => v && typeof v === 'object' && !Array.isArray(v) || k === 'p_action' || k === 'p_players' ? JSON.stringify(v) : v))).rows[0].value;
};
const rpc = (name, args) => callOn(db, name, args);
const op = async (sql, args) => { await as(db, null, 'postgres'); return (await db.query(sql, args)).rows; };
const login = async (client, id, aal = 'aal2') => {
 await client.query('reset role');
 await client.query("select set_config('request.jwt.claims',$1,false)", [JSON.stringify({ sub: id, role: 'authenticated', is_anonymous: false, aal })]);
 await client.query('set role authenticated');
};
const S = ids.super, WHY = 'Lý do kiểm thử';
const sa = () => login(db, S);
const me = id => login(db, id, 'aal1');
const asSuper = async (name, args) => { await sa(); return rpc(name, args); };
const last = async () => (await asSuper('list_admin_audit', { p_limit: 1 })).items[0];
const code = async work => { try { await work; return 'ok'; } catch (e) { return e.message; } };
const mail = id => `u-${id.slice(0, 8)}@example.invalid`;
const newUser = async (name, extra = {}) => {
 const id = randomUUID();
 await op('insert into auth.users(id,email,raw_user_meta_data,email_confirmed_at) values($1,$2,$3,now())', [id, extra.email ?? mail(id), { display_name: name, ingame_name: extra.ign ?? name.toLowerCase() }]);
 return id;
};
const createRoom = name => rpc('create_room_v2', { p_command_id: randomUUID(), p_name: name, p_room_mode: 'NORMAL' });
const act = async (id, action) => rpc('command_community', { p_community_id: id, p_expected_version: (await rpc('read_community', { p_community_id: id })).version, p_command_id: randomUUID(), p_action: action });
const settings = name => ({ name, description: '', rules: '', join_mode: 'open', moderated: false });
const comp = action => rpc('command_competition', { p_command_id: randomUUID(), p_action: action });
const cfg = async key => asSuper('read_app_config_admin', { p_key: key });
const apply = async (key, patch) => { const c = await cfg(key); return rpc('apply_app_config', { p_key: key, p_expected_version: c.version, p_value: { ...c.value, ...patch }, p_reason: WHY }); };
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column email_confirmed_at timestamptz; grant select on public.profiles to authenticated');
 for (const name of ['20261130_01_game_roster_foundation', '20261130_02_room_modes_v2_schema', '20261130_03_room_commands_security',
  '20261130_04_room_preparation_queue', '20261130_05_games_results_assignments', '20261130_06_normal_match_rotation',
  '20261130_07_room_reads_legacy_compat', '20261201_09_admin_result_correction', '20261130_08_room_modes_activation',
  '20261210_10_room_flow_v2', '20261210_11_community_core', '20261210_12_community_event_rooms', '20261211_13_room_discovery',
  '20261218_14_team_tournament_schema', '20261218_15_competition_graph', '20261218_16_competition_commands', '20261218_17_competition_progression',
  '20261218_18_competition_rooms', '20261218_19_competition_reads', '20261221_20_competition_historical_snapshot_room_phase',
  '20261222_21_competition_roster_lock', '20261222_22_room_turns', '20261222_23_room_broadcast',
  '20261222_24_platform_admin_accounts', '20261222_25_platform_admin_config', '20261222_26_platform_admin_moderation',
  '20261224_27_broadcast_v2', '20261224_28_broadcast_v2_feature']) {
  // Fixture limitation: the drift assertion pins Production bodies of the role guards, which bootstrap() installs in an
  // equivalent form. Only that assertion call is skipped; every other statement runs unchanged.
  const source = migration(name).replace(/^select public\.competition_assert_core\([^)]*\);/gm, '');
  try { await db.query(source); } catch (e) { throw new Error(`${name}: ${e.message} ${e.detail ?? ''} ${e.where ?? ''}`); }
 }

 // ---------- Coverage of guards and grants ----------
 const publicTables = await op(`select c.relname,c.relrowsecurity rls,exists(select from pg_trigger g where g.tgrelid=c.oid and g.tgname='a0_platform_write_guard' and g.tgenabled='O') guarded
  from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','p')`);
 eq(publicTables.filter(t => !t.guarded).map(t => t.relname).sort(), ['announcement_reads', 'platform_notifications'], 'every other public table has the write guard');
 const own = ['admin_audit', 'account_restrictions', 'app_maintenance', 'platform_notifications', 'platform_role_invites', 'app_settings', 'app_setting_revisions',
  'app_assets', 'series_hero_base', 'platform_reports', 'announcements', 'announcement_reads'];
 eq(await op(`select count(*)::int n from pg_class c where c.relname=any($1) and c.relnamespace='public'::regnamespace and c.relrowsecurity
  and not exists(select from unnest(array['anon','authenticated','service_role']) r,unnest(array['SELECT','INSERT','UPDATE','DELETE','TRUNCATE']) p where has_table_privilege(r,c.oid,p))`, [own]), [{ n: own.length }]);
 const adminRpcs = ['list_platform_accounts', 'read_platform_account', 'set_platform_role', 'restrict_account', 'lift_restriction', 'create_role_invite', 'list_role_invites', 'revoke_role_invite',
  'apply_app_config', 'rollback_app_config', 'read_app_config_admin', 'upload_app_asset', 'start_maintenance', 'stop_maintenance', 'list_platform_reports', 'list_platform_targets',
  'moderate_content', 'set_community_lock', 'close_room_as_platform', 'cancel_tournament_as_platform', 'reassign_lead', 'list_announcements', 'save_announcement', 'stop_announcement',
  'list_admin_audit', 'read_platform_overview'];
 const signedIn = ['accept_role_invite', 'report_content', 'mark_inbox_read'], open = ['read_app_config', 'read_app_asset', 'read_app_inbox', 'read_community_lock'];
 const mig = ['24_platform_admin_accounts', '25_platform_admin_config', '26_platform_admin_moderation'].map(n => migration(`20261222_${n}`)).join('\n');
 const created = [...mig.matchAll(/create function public\.([a-z_0-9]+)\(/g)].map(m => m[1]);
 const access = await op(`select proname name,has_function_privilege('anon',oid,'execute') anon,has_function_privilege('authenticated',oid,'execute') auth,
  has_function_privilege('service_role',oid,'execute') service,proowner='postgres'::regrole owned,prosecdef definer,proconfig::text config from pg_proc where pronamespace='public'::regnamespace and proname=any($1)`, [created]);
 eq(access.length, created.length);
 for (const f of access) {
  eq([f.name, f.anon, f.auth, f.service, f.owned], [f.name, open.includes(f.name), [...adminRpcs, ...signedIn, ...open].includes(f.name), false, true]);
  ok(/search_path=pg_catalog/.test(f.config), `${f.name} pins search_path`);
 }

 // ---------- Fixtures ----------
 const linh = await newUser('Linh', { ign: 'linhmid' }), duc = await newUser('Đức Hoàng', { ign: 'ducadc' }), mai = await newUser('Mai', { ign: 'maisp' });
 const anon = randomUUID();
 await op('insert into auth.users(id,is_anonymous) values($1,true)', [anon]);

 // ---------- Every admin RPC rejects guest, anonymous, User, Admin and a Super Admin without a second factor ----------
 const sample = { p_target: linh, p_id: randomUUID(), p_expected_role: 'user', p_role: 'admin', p_reason: WHY, p_kind: 'mute', p_days: null, p_email: 'x@example.invalid', p_key: 'settings',
  p_expected_version: 1, p_value: {}, p_to: 1, p_mime: 'image/png', p_base64: '', p_delay_minutes: 0, p_minutes: 20, p_op: 'hide', p_locked: true, p_confirm_name: 'x', p_expected: linh, p_user: linh };
 const args = Object.fromEntries((await op(`select proname,proargnames names,pronargs n from pg_proc where pronamespace='public'::regnamespace and proname=any($1)`, [adminRpcs]))
  .map(f => [f.proname, Object.fromEntries((f.names ?? []).slice(0, f.n).filter(n => n in sample).map(n => [n, sample[n]]))]));
 for (const name of adminRpcs) {
  await as(db, null, 'anon'); await reject(rpc(name, args[name]), /permission denied/);
  await as(db, anon, 'authenticated', true); await reject(rpc(name, args[name]), 'not_authenticated');
  await login(db, linh); await reject(rpc(name, args[name]), 'not_super_admin');
  await login(db, ids.owner); await reject(rpc(name, args[name]), 'not_super_admin');
  await login(db, S, 'aal1'); await reject(rpc(name, args[name]), 'mfa_required');
 }
 eq((await op('select (select count(*) from admin_audit)::int a,(select count(*) from account_restrictions)::int r'))[0], { a: 0, r: 0 }, 'rejected calls leave no trace');

 // ---------- Accounts and roles ----------
 let list = await asSuper('list_platform_accounts', { p_query: 'duc' });
 eq([list.total, list.items.map(i => i.display_name)], [1, ['Đức Hoàng']], 'search ignores diacritics');
 eq((await rpc('list_platform_accounts', { p_query: 'LINHM' })).items.map(i => i.handle), ['linhmid']);
 eq((await rpc('list_platform_accounts', { p_filter: 'super_admin' })).items.map(i => i.user_id), [S]);
 list = await rpc('list_platform_accounts', { p_limit: 2, p_offset: 0 });
 eq([list.items.length, list.total], [2, 7], 'anonymous identities are not listed');
 ok(!JSON.stringify(list).includes('@example.invalid'), 'no email in the list');
 await reject(rpc('list_platform_accounts', { p_limit: 51 }), 'invalid_input');
 const setRole = (target, from, to, why = WHY) => rpc('set_platform_role', { p_target: target, p_expected_role: from, p_role: to, p_reason: why });
 await sa();
 await reject(setRole(S, 'super_admin', 'user'), 'cannot_target_self');
 await op("select public.assign_platform_role($1,'super_admin','local fixture','second super')", [mai]);
 await sa();
 await reject(setRole(mai, 'super_admin', 'user'), 'cannot_target_super_admin');
 await reject(rpc('restrict_account', { p_target: mai, p_kind: 'lock', p_days: 1, p_reason: WHY }), 'cannot_target_super_admin');
 await reject(setRole(linh, 'user', 'super_admin'), 'invalid_input');
 await reject(setRole(linh, 'admin', 'user'), 'role_changed');
 await reject(setRole(linh, 'user', 'admin', ' x '), 'reason_required');
 await reject(setRole(linh, 'user', 'admin', 'x'.repeat(201)), 'reason_required');
 await reject(setRole(randomUUID(), 'user', 'admin'), 'not_found');
 await reject(setRole(anon, 'user', 'admin'), 'not_found');
 await setRole(linh, 'user', 'admin');
 await reject(setRole(linh, 'user', 'admin'), 'role_changed');
 let entry = await last();
 eq([entry.area, entry.summary, entry.before, entry.after, entry.reason, entry.actor_name], ['acc', 'Cấp quyền Admin cho Linh', 'User', 'Admin', WHY, 'super']);
 eq(await op('select old_role,new_role,operator_reference from platform_role_audit where target_user_id=$1', [linh]), [{ old_role: 'player', new_role: 'organizer', operator_reference: `super_admin:${S}` }]);
 await me(linh);
 eq(await rpc('read_my_platform_role'), 'admin');
 eq((await rpc('read_app_inbox')).notifications.map(n => [n.title, n.read]), [['Bạn đã có quyền Admin', false]]);
 // The invoker-only operator function stays unreachable for clients.
 await sa(); await reject(rpc('assign_platform_role', { p_target: duc, p_role: 'admin', p_operator: 'x', p_reason: 'y' }), /permission denied/);
 // Two super admins act at once: exactly one change wins.
 const b = await cluster.connect(); await login(b, mai); await sa();
 const race = await Promise.all([code(setRole(duc, 'user', 'admin')), code(callOn(b, 'set_platform_role', { p_target: duc, p_expected_role: 'user', p_role: 'admin', p_reason: WHY }))]);
 eq(race.sort(), ['ok', 'role_changed']);
 await op("select public.assign_platform_role($1,'user','local fixture','restore')", [mai]);
 await login(b, mai); await reject(callOn(b, 'read_platform_overview'), 'not_super_admin');

 // ---------- Restrictions: mute and lock ----------
 await me(linh);
 const cid = await rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội Linh') });
 const roomId = (await createRoom('Phòng của Linh')).room_id;
 await me(mai); await act(cid, { type: 'join' });
 await act(cid, { type: 'create_post', body: 'Bài của Mai', announcement: false });
 const postId = (await rpc('read_community', { p_community_id: cid })).posts[0].id;
 await sa();
 const detail = await rpc('read_platform_account', { p_target: linh });
 eq([detail.role, detail.open_rooms.map(r => r.name), detail.leads.map(c => c.name), detail.is_me], ['admin', ['Phòng của Linh'], ['Hội Linh'], false]);
 const restrict = (t, kind, days = null) => rpc('restrict_account', { p_target: t, p_kind: kind, p_days: days, p_reason: WHY });
 await reject(restrict(S, 'lock'), 'cannot_target_self');
 await reject(restrict(mai, 'mute', 7), 'invalid_input');
 await reject(restrict(mai, 'lock', 2), 'invalid_input');
 await restrict(mai, 'mute');
 await reject(restrict(mai, 'lock', 7), 'already_restricted');
 await reject(setRole(mai, 'user', 'admin'), 'target_restricted');
 await me(mai);
 await reject(act(cid, { type: 'create_post', body: 'Nữa', announcement: false }), 'account_muted');
 await reject(act(cid, { type: 'comment', post_id: postId, body: 'Nữa' }), 'account_muted');
 await act(cid, { type: 'like_post', post_id: postId, like: true });
 eq((await rpc('read_app_inbox')).restriction.kind, 'mute');
 await sa(); await rpc('lift_restriction', { p_target: mai, p_reason: WHY });
 await reject(rpc('lift_restriction', { p_target: mai, p_reason: WHY }), 'not_restricted');
 await restrict(mai, 'lock', 7); await restrict(linh, 'lock');
 eq((await last()).after, 'Khóa vĩnh viễn');
 eq((await rpc('list_platform_accounts', { p_filter: 'restricted' })).items.map(i => i.restriction.days), [null, 7]);
 eq((await rpc('read_platform_overview')).orphans.map(o => [o.kind, o.name]), [['community', 'Hội Linh']]);
 // A locked session that is already open can write nothing, through RPCs or direct grants.
 await me(linh);
 for (const work of [() => createRoom('Phòng mới'), () => act(cid, { type: 'create_post', body: 'x', announcement: false }), () => act(cid, { type: 'update_settings', settings: settings('Tên mới') }),
  () => rpc('read_room_state_v2', { p_room_id: roomId }).then(s => rpc('close_room_v2', { p_room_id: roomId, p_version: s.room.version, p_command_id: randomUUID() })), () => comp({ type: 'create_tournament', community_id: cid, name: 'Giải', scope: 'PUBLIC', format: 'SE' }),
  () => rpc('request_game_uid_change', { new_game_uid: '123456' }),
  () => db.query("update public.profiles set display_name='Hack' where id=$1", [linh])]) await reject(work(), 'account_locked');
 await me(mai);
 await reject(act(cid, { type: 'leave' }), 'account_locked');
 await reject(rpc('report_content', { p_kind: 'community', p_id: cid, p_reason: 'x' }), 'account_locked');
 eq((await rpc('read_community', { p_community_id: cid })).my_role, 'member', 'reading still works');
 const inbox = await rpc('read_app_inbox');
 eq([inbox.restriction.kind, inbox.restriction.reason], ['lock', WHY]);
 await rpc('mark_inbox_read', { p_announcements: [], p_notifications: inbox.notifications.map(n => n.id) });
 ok((await rpc('read_app_inbox')).notifications.every(n => n.read), 'a locked account can still read notices');
 // Expiry frees the account without anybody acting, and a new restriction is possible afterwards.
 await op("update account_restrictions set until=now()-interval '1 second' where user_id=$1 and lifted_at is null", [mai]);
 await me(mai); await act(cid, { type: 'like_post', post_id: postId, like: false });
 await sa(); await restrict(mai, 'lock', 1); await rpc('lift_restriction', { p_target: mai, p_reason: WHY }); await rpc('lift_restriction', { p_target: linh, p_reason: WHY });

 // ---------- The journal cannot be rewritten ----------
 for (const sql of ["update admin_audit set reason='x'", 'delete from admin_audit', 'truncate admin_audit', 'delete from app_setting_revisions', 'truncate app_setting_revisions'])
  await reject(op(sql), 'append_only_record');

 // ---------- Role invites ----------
 const guest = await newUser('Khách Mời', { email: 'moi@example.invalid' }), wrong = await newUser('Sai Email');
 await sa();
 await reject(rpc('create_role_invite', { p_email: 'khong-phai-email', p_reason: WHY }), 'invalid_email');
 await reject(rpc('create_role_invite', { p_email: mail(linh), p_reason: WHY }), 'already_admin');
 const invite = await rpc('create_role_invite', { p_email: ' MOI@example.invalid ', p_reason: WHY });
 eq((await rpc('list_role_invites')).map(i => i.email), ['moi@example.invalid']);
 ok(!JSON.stringify(await op('select * from platform_role_invites')).includes(invite.token), 'plain token is never stored');
 await sa(); await reject(rpc('create_role_invite', { p_email: 'moi@example.invalid', p_reason: WHY }), 'invite_exists');
 const accept = token => rpc('accept_role_invite', { p_token: token });
 await me(wrong); await reject(accept(invite.token), 'invite_email_mismatch'); await reject(accept('0'.repeat(64)), 'invite_invalid'); await reject(accept("' or 1=1"), 'invite_invalid');
 await as(db, anon, 'authenticated', true); await reject(accept(invite.token), 'not_authenticated');
 await op('update auth.users set email_confirmed_at=null where id=$1', [guest]);
 await me(guest); await reject(accept(invite.token), 'invite_email_unverified');
 await op('update auth.users set email_confirmed_at=now() where id=$1', [guest]);
 await op("update platform_role_invites set expires_at=now()-interval '1 second' where id=$1", [invite.id]);
 await me(guest); await reject(accept(invite.token), 'invite_expired');
 await sa(); const second = await rpc('create_role_invite', { p_email: 'moi@example.invalid', p_reason: WHY });
 await me(guest); await accept(second.token); eq(await rpc('read_my_platform_role'), 'admin'); await reject(accept(second.token), 'invite_invalid');
 await sa(); const third = await rpc('create_role_invite', { p_email: 'sau@example.invalid', p_reason: WHY });
 await rpc('revoke_role_invite', { p_id: third.id }); await reject(rpc('revoke_role_invite', { p_id: third.id }), 'not_found');
 const late = await newUser('Đến Sau', { email: 'sau@example.invalid' }); await me(late); await reject(accept(third.token), 'invite_invalid');

 // ---------- Configuration ----------
 const invalid = async (key, patch, detail) => { const c = await cfg(key); await assert.rejects(rpc('apply_app_config', { p_key: key, p_expected_version: c.version, p_value: { ...c.value, ...patch }, p_reason: WHY }),
  e => { assert.equal(e.message, 'invalid_config', e.message); assert.equal(e.detail, detail); return true; }); checks++; };
 for (const [patch, detail] of [[{ open: 0 }, 'open'], [{ open: 21 }, 'open'], [{ open: 2.5 }, 'open'], [{ open: '5' }, 'open'], [{ post: 2001 }, 'post'], [{ early: 4 }, 'early'], [{ uid: 91 }, 'uid'], [{ room: 1 }, 'room'], [{ extra: true }, 'keys']]) await invalid('settings', patch, detail);
 const cat = (await cfg('catalog')).value, ui = (await cfg('ui')).value;
 for (const [patch, detail] of [[{ ranks: { ...cat.ranks, 'cao-thu': 20 } }, 'cao-thu'], [{ ranks: { ...cat.ranks, 'dong-iii': 0 } }, 'dong-iii'], [{ ranks: { 'dong-iii': 1 } }, 'keys'], [{ tiers: { ...cat.tiers, 5: 2 } }, 'tier-5'],
  [{ add: [{ name: 'airi', role: 'Sát thủ' }] }, 'hero-duplicate'], [{ add: [{ name: 'dieu  thuyen'.replace('  ', ' '), role: 'Pháp sư' }] }, 'hero-duplicate'], [{ add: [{ name: 'Mới', role: 'Hỗ trợ' }] }, 'hero-role'],
  [{ off: ['Không Có'] }, 'hero-hidden'], [{ off: ['Airi', 'Airi'] }, 'hero-hidden']]) await invalid('catalog', patch, detail);
 const heroes = (await op('select hero from series_hero_base order by hero')).map(r => r.hero);
 await invalid('catalog', { off: heroes.slice(5) }, 'hero-minimum');
 for (const [patch, detail] of [[{ preset: 'x' }, 'preset'], [{ accent: 'red' }, 'accent'], [{ accent: '#123456' }, 'contrast'], [{ logo: randomUUID() }, 'logo'], [{ title: ' ' }, 'title'], [{ cta: 'x'.repeat(25) }, 'cta'],
  [{ discord: 'http://discord.gg/x' }, 'discord'], [{ youtube: 'javascript:alert(1)' }, 'youtube'], [{ blocks: ['feat'] }, 'blocks'], [{ blocks: ['feat', 'feat', 'how', 'rooms'] }, 'blocks'], [{ hide: ['x'] }, 'hide'],
  [{ art: { landing: '../../secret.png' } }, 'art'], [{ art: { nope: '01-Dau-an-Viet/01-A.jpg' } }, 'art'], [{ evFrom: '2027-02-31' }, 'event-dates'], [{ evFrom: '2027-03-01' }, 'event-dates']]) await invalid('ui', patch, detail);
 await sa();
 eq(Number((await op("select round(public.color_contrast('#000000','#ffffff'),2) c"))[0].c), 21);
 eq(Number((await op("select round(public.color_contrast('#777777','#ffffff'),2) c"))[0].c), 4.48);
 await reject(asSuper('apply_app_config', { p_key: 'settings', p_expected_version: 9, p_value: {}, p_reason: WHY }), 'config_changed');
 await reject(apply('settings', {}), 'no_change');
 await reject(apply('nope', {}), 'not_found');
 eq(await apply('settings', { open: 1, room: true, post: 200 }), 2);
 entry = await last();
 eq([entry.summary, entry.changes], ['Áp dụng 2 thay đổi cài đặt', [{ path: 'open', from: 5, to: 1 }, { path: 'post', from: 2000, to: 200 }]]);
 // Limits and switches are enforced by the database.
 await me(linh); await reject(createRoom('Phòng thứ hai'), 'room_limit');
 await reject(act(cid, { type: 'create_post', body: 'x'.repeat(201), announcement: false }), 'post_too_long');
 const c1 = await cluster.connect(), c2 = await cluster.connect(); await login(c1, duc, 'aal1'); await login(c2, duc, 'aal1');
 const make = c => code(callOn(c, 'create_room_v2', { p_command_id: randomUUID(), p_name: 'Cùng lúc', p_room_mode: 'NORMAL' }));
 eq((await Promise.all([make(c1), make(c2)])).sort(), ['ok', 'room_limit'], 'the limit holds for simultaneous requests');
 await apply('settings', { open: 5, room: false, comm: false, cup: false, reg: false });
 await me(linh); await reject(createRoom('Phòng tắt'), 'feature_off');
 await reject(comp({ type: 'create_tournament', community_id: cid, name: 'Giải', scope: 'PUBLIC', format: 'SE' }), 'feature_off');
 await me(ids.owner); await reject(rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội mới') }), 'feature_off');
 await reject(newUser('Đăng ký'), 'registration_closed');
 await op('insert into auth.users(id,is_anonymous) values($1,true)', [randomUUID()]);
 await reject(op('update auth.users set is_anonymous=false,email=$2 where id=$1', [anon, 'a@example.invalid']), 'registration_closed');
 await apply('settings', { room: true, comm: true, cup: true, reg: true, de: false, early: 60, uid: 7 });
 await me(linh); await reject(comp({ type: 'create_tournament', community_id: cid, name: 'Giải', scope: 'PUBLIC', format: 'DE' }), 'format_off');
 await op("update game_profiles set game_uid=null,uid_change_available_at=null where user_id=$1", [linh]);
 await me(linh); await rpc('request_game_uid_change', { new_game_uid: '99887766' });
 eq((await op("select round(extract(epoch from uid_change_available_at-uid_changed_at)/86400)::int d from game_profiles where user_id=$1", [linh]))[0].d, 7);
 await me(mai);
 const event = (name, minutes) => ({ name, starts_at: new Date(Date.now() + minutes * 60000).toISOString(), format: 'single', host_id: linh, note: '', recurring: false });
 await me(linh); await act(cid, { type: 'create_event', event: event('Kèo 50 phút', 50) }); await act(cid, { type: 'create_event', event: event('Kèo 90 phút', 90) });
 const evs = (await rpc('read_community', { p_community_id: cid })).events;
 await me(mai); for (const e of evs) await act(cid, { type: 'rsvp', event_id: e.id, kind: 'going' });
 await reject(rpc('open_event_room', { p_event_id: evs.find(e => e.name === 'Kèo 90 phút').id, p_command_id: randomUUID() }), 'too_early');
 const eventRoom = randomUUID(); eq(await rpc('open_event_room', { p_event_id: evs.find(e => e.name === 'Kèo 50 phút').id, p_command_id: eventRoom }), eventRoom);
 // Rollback creates a new version from an old one.
 const before = await cfg('settings');
 await reject(rpc('rollback_app_config', { p_key: 'settings', p_expected_version: before.version, p_to: 99, p_reason: WHY }), 'not_found');
 eq(await rpc('rollback_app_config', { p_key: 'settings', p_expected_version: before.version, p_to: 1, p_reason: WHY }), before.version + 1);
 const after = await cfg('settings');
 eq([after.value.open, after.value.early, after.revisions.map(r => r.version)], [5, 15, [5, 4, 3, 2, 1]]);
 // Catalogue drives the hero table used by the assignment functions.
 await apply('catalog', { add: [{ name: 'Tướng Mới', role: 'Đấu sĩ' }], off: ['Airi'] });
 await me(mai);
 let pool = (await db.query('select hero from public.series_hero_catalog')).rows.map(r => r.hero);
 eq([pool.includes('Tướng Mới'), pool.includes('Airi'), pool.length], [true, false, heroes.length]);
 await sa(); await rpc('rollback_app_config', { p_key: 'catalog', p_expected_version: 2, p_to: 1, p_reason: WHY });
 eq((await op('select hero from series_hero_catalog order by hero')).map(r => r.hero), heroes);
 await apply('gamedata', { items: [{ id: 'kiem-moi', name: 'Kiếm mới', price: 100 }] });
 eq((await last()).summary, 'Áp dụng 1 thay đổi trang bị, ngọc, phép');
 await invalid('gamedata', { items: [{ id: 'a b', name: 'x' }] }, 'items');
 await invalid('gamedata', { spells: [{ id: 'a', name: 'x' }, { id: 'a', name: 'y' }] }, 'spells');
 // Assets: only real PNG/WebP bytes, deduplicated, usable as logo.
 const png = Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), Buffer.alloc(32, 1)]).toString('base64');
 await sa();
 await reject(rpc('upload_app_asset', { p_mime: 'image/png', p_base64: Buffer.from('<svg onload=alert(1)>').toString('base64') }), 'invalid_image');
 await reject(rpc('upload_app_asset', { p_mime: 'image/svg+xml', p_base64: png }), 'invalid_image');
 await reject(rpc('upload_app_asset', { p_mime: 'image/png', p_base64: '%%%' }), 'invalid_image');
 const logo = await rpc('upload_app_asset', { p_mime: 'image/png', p_base64: png });
 eq(await rpc('upload_app_asset', { p_mime: 'image/png', p_base64: png }), logo);
 await apply('ui', { logo, accent: '#ffd27a', preset: 'tet' });
 await as(db, null, 'anon');
 eq(await rpc('read_app_asset', { p_id: logo }), { mime: 'image/png', base64: png });
 const pub = await rpc('read_app_config');
 eq([Object.keys(pub).sort(), pub.ui.value.preset, pub.ui.version], [['catalog', 'settings', 'ui'], 'tet', 2]);
 await reject(db.query('select * from public.app_settings'), /permission denied/);

 // ---------- Moderation ----------
 await me(mai); await act(cid, { type: 'create_post', body: 'Bán acc giá rẻ', announcement: false });
 const bad = (await rpc('read_community', { p_community_id: cid })).posts.find(p => p.body === 'Bán acc giá rẻ').id;
 await me(ids.user); await act(cid, { type: 'join' }); await act(cid, { type: 'report_post', post_id: bad, reason: 'Quảng cáo' });
 await act(cid, { type: 'comment', post_id: postId, body: 'Chơi gà quá' });
 const comment = (await rpc('read_community', { p_community_id: cid })).posts.find(p => p.id === postId).comments[0].id;
 await reject(rpc('report_content', { p_kind: 'comment', p_id: comment, p_reason: 'x' }), 'cannot_report_self');
 await rpc('report_content', { p_kind: 'community', p_id: cid, p_reason: 'Thu tiền' });
 await me(late); await reject(rpc('report_content', { p_kind: 'comment', p_id: comment, p_reason: 'x' }), 'not_member'); await rpc('report_content', { p_kind: 'community', p_id: cid, p_reason: 'Thu tiền' });
 await rpc('report_content', { p_kind: 'community', p_id: cid, p_reason: 'Thu tiền thành viên' });
 await me(mai); await rpc('report_content', { p_kind: 'comment', p_id: comment, p_reason: 'Xúc phạm' });
 let reports = await asSuper('list_platform_reports');
 eq(reports.map(r => [r.kind, r.count, r.author_name]), [['community', 2, 'Linh'], ['comment', 1, 'user'], ['post', 1, 'Mai']]);
 eq((await rpc('read_platform_overview')).reports, 3);
 const moderate = (kind, id, p_op) => rpc('moderate_content', { p_kind: kind, p_id: id, p_op, p_reason: WHY });
 await moderate('post', bad, 'hide'); await reject(moderate('post', bad, 'hide'), 'state_changed');
 await moderate('comment', comment, 'hide'); await reject(moderate('community', cid, 'hide'), 'invalid_input');
 await moderate('community', cid, 'dismiss'); await reject(moderate('community', cid, 'dismiss'), 'state_changed');
 eq(await rpc('list_platform_reports'), []);
 await me(linh);
 await reject(act(cid, { type: 'moderate_post', post_id: bad, op: 'unhide' }), 'platform_hidden');
 ok((await rpc('read_app_inbox')).notifications.some(n => n.title.includes('đã bị ẩn')), 'the community lead is told');
 // Community lock.
 const lock = (locked, id = cid) => rpc('set_community_lock', { p_id: id, p_locked: locked, p_reason: WHY });
 await sa(); await lock(true); await reject(lock(true), 'state_changed');
 await as(db, null, 'anon'); eq(await rpc('read_community_lock', { p_id: cid }), WHY);
 await me(linh);
 for (const a of [{ type: 'create_post', body: 'x', announcement: false }, { type: 'update_settings', settings: settings('Đổi') }, { type: 'create_event', event: event('Kèo', 90) }, { type: 'invite', user_id: late },
  { type: 'delete_community', confirm_name: 'Hội Linh' }, { type: 'comment', post_id: postId, body: 'x' }, { type: 'like_post', post_id: postId, like: true }]) await reject(act(cid, a), 'community_locked');
 await reject(comp({ type: 'create_tournament', community_id: cid, name: 'Giải', scope: 'PUBLIC', format: 'SE' }), 'community_locked');
 await me(late); await reject(act(cid, { type: 'join' }), 'community_locked');
 await me(ids.user); await act(cid, { type: 'leave' }); eq((await rpc('read_community', { p_community_id: cid })).my_role, null, 'leaving stays possible');
 await sa(); await lock(false);
 await me(linh); await act(cid, { type: 'create_post', body: 'Mở lại rồi', announcement: false });

 // ---------- Rooms ----------
 const people = async (room, n) => { for (let i = 0; i < n; i++) await rpc('add_room_player_v2', { p_room_id: room, p_version: (await rpc('read_room_state_v2', { p_room_id: room })).room.version, p_command_id: randomUUID(), p_display_name: `Người ${i}` }); };
 const state = room => rpc('read_room_state_v2', { p_room_id: room });
 const cmd = async (name, room, extra = {}) => rpc(name, { p_room_id: room, p_version: (await state(room)).room.version, p_command_id: randomUUID(), ...extra });
 const play = async room => {
  await people(room, 10); const prep = (await cmd('prepare_game_v2', room)).preparation_id, s = await state(room);
  const chosen = s.current_players ?? s.currentPlayers ?? s.players;
  await cmd('save_preparation_lineup_v2', room, { p_preparation_id: prep, p_players: chosen.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random', skill_value: null, skill_score: null })) });
  return (await cmd('start_game_v2', room, { p_preparation_id: prep })).game_id;
 };
 const fight = randomUUID(); await rpc('create_room_v2', { p_command_id: fight, p_name: 'Phòng đang đấu', p_room_mode: 'COMPETITIVE', p_best_of: 3 });
 const running = await play(fight);
 eq((await state(fight)).room.phase_v2, 'IN_GAME');
 const close = id => rpc('close_room_as_platform', { p_id: id, p_reason: WHY });
 await sa(); await close(fight); await reject(close(fight), 'state_changed'); await reject(close(randomUUID()), 'not_found');
 eq(await op(`select r.status,r.phase_v2,s.complete,s.aborted,g.cancelled_at is not null cancelled,g.winner from rooms r join room_series s on s.room_id=r.id join series_games g on g.series_id=s.id where r.id=$1`, [fight]),
  [{ status: 'closed', phase_v2: 'CLOSED', complete: true, aborted: true, cancelled: true, winner: null }]);
 eq((await op("select count(*)::int n from room_queue_entries where room_id=$1 and status in ('waiting','selected')", [fight]))[0].n, 0);
 await sa(); await close(roomId); await close(eventRoom);
 await me(linh); ok((await rpc('read_app_inbox')).notifications.some(n => n.title === 'Phòng Phòng đang đấu đã bị đóng'));

 // ---------- Maintenance ----------
 const arena = randomUUID(); await rpc('create_room_v2', { p_command_id: arena, p_name: 'Phòng bảo trì', p_room_mode: 'COMPETITIVE', p_best_of: 3 });
 const live = await play(arena), waiting = (await createRoom('Phòng chờ')).room_id;
 await sa();
 await reject(rpc('start_maintenance', { p_delay_minutes: 5, p_minutes: 20, p_reason: WHY }), 'invalid_input');
 await rpc('start_maintenance', { p_delay_minutes: 15, p_minutes: 60, p_reason: WHY });
 await reject(rpc('start_maintenance', { p_delay_minutes: 0, p_minutes: 60, p_reason: WHY }), 'state_changed');
 await me(linh); await rpc('add_room_player_v2', { p_room_id: waiting, p_version: (await state(waiting)).room.version, p_command_id: randomUUID(), p_display_name: 'Trước giờ' });
 await sa(); await rpc('stop_maintenance'); await reject(rpc('stop_maintenance'), 'state_changed');
 await rpc('start_maintenance', { p_delay_minutes: 0, p_minutes: 20, p_reason: WHY });
 await me(linh);
 await reject(createRoom('Phòng mới'), 'maintenance'); await reject(cmd('add_room_player_v2', waiting, { p_display_name: 'x' }), 'maintenance');
 await reject(act(cid, { type: 'create_post', body: 'x', announcement: false }), 'maintenance'); await reject(newUser('Lúc bảo trì'), 'maintenance');
 await me(linh);
 await cmd('confirm_game_result_v2', arena, { p_game_id: live, p_match_id: null, p_winner: 'a', p_confirm: true });
 eq((await state(arena)).room.phase_v2 === 'IN_GAME', false, 'a running Game still gets its result');
 const nextPrep = (await op("select id from room_game_preparations where room_id=$1 and state='draft'", [arena]))[0];
 await me(linh); if (nextPrep) await reject(cmd('start_game_v2', arena, { p_preparation_id: nextPrep.id }), 'maintenance'); else checks++;
 await as(db, null, 'anon'); eq((await rpc('read_app_inbox')).maintenance.minutes, 20);
 await sa(); await rpc('stop_maintenance'); await me(linh); await cmd('add_room_player_v2', waiting, { p_display_name: 'Sau bảo trì' });

 // ---------- Tournaments: cancel and reassign ----------
 const captains = [];
 for (let t = 0; t < 2; t++) {
  const cap = await newUser(`Đội trưởng ${t}`); captains.push(cap);
  await me(cap); await act(cid, { type: 'join' }); const req = (await comp({ type: 'request_team', community_id: cid, name: `Đội ${t}`, logo: '' })).request_id;
  await me(linh); const team = (await comp({ type: 'review_team', request_id: req, decision: 'approve' })).team_id; captains[t] = { cap, team };
  let v = 0;
  for (let i = 0; i < 4; i++) { const u = await newUser(`TV ${t}${i}`); await me(u); await act(cid, { type: 'join' }); await me(cap);
   v = (await op('select version::int v from competition_teams where id=$1', [team]))[0].v; await me(cap); await comp({ type: 'add_member', team_id: team, account_id: u, version: v }); }
 }
 await me(linh);
 const tid = (await comp({ type: 'create_tournament', community_id: cid, name: 'Cúp Mùa Đông', scope: 'PUBLIC', format: 'SE' })).tournament_id;
 const tv = async () => (await rpc('read_competition', { p_tournament_id: tid })).version;
 const tour = async (type, extra = {}) => comp({ type, tournament_id: tid, version: await tv(), ...extra });
 await tour('publish');
 for (const { cap, team } of captains) { await me(cap); await comp({ type: 'register_team', tournament_id: tid, team_id: team }); }
 await me(linh);
 for (const r of (await rpc('read_competition', { p_tournament_id: tid })).registrations) await tour('review_registration', { registration_id: r.id, decision: 'approve' });
 await tour('close_registration'); await tour('generate');
 let cup = await rpc('read_competition', { p_tournament_id: tid });
 for (const [i, s] of cup.graph.initial.entries()) await tour('place', { slot: s.slot, team_id: captains[i].team });
 cup = await rpc('read_competition', { p_tournament_id: tid });
 const cupRoom = await rpc('open_competition_room', { p_tournament_id: tid, p_node_id: cup.matches[0].node_id });
 await sa(); await reject(close(cupRoom), 'tournament_room');
 const reassign = (kind, id, from, to) => rpc('reassign_lead', { p_kind: kind, p_id: id, p_expected: from, p_user: to, p_reason: WHY });
 await reject(reassign('tournament', tid, linh, mai), 'lead_not_eligible');
 await reject(reassign('tournament', tid, mai, duc), 'state_changed');
 await restrict(duc, 'mute'); await reject(reassign('tournament', tid, linh, duc), 'lead_not_eligible'); await rpc('lift_restriction', { p_target: duc, p_reason: WHY });
 await reassign('tournament', tid, linh, duc);
 await me(linh); await reject(tour('issue_invitation'), 'NOT_BTC');
 await me(duc); eq((await rpc('read_competition_room', { p_room_id: cupRoom })).can_manage, true);
 const roomVersion = async () => (await op('select version::int v from rooms where id=$1', [cupRoom]))[0].v;
 const roster = await op('select tm.account_id,tm.team_id from competition_team_members tm where team_id=any($1) order by team_id,account_id', [captains.map(c => c.team)]);
 const match = (await op('select team_a from competition_matches where room_id=$1', [cupRoom]))[0];
 const slots = { a: 0, b: 0 }, players = roster.map(p => { const side = p.team_id === match.team_a ? 'a' : 'b'; return { account_id: p.account_id, side, slot: ++slots[side] }; });
 const inRoom = async p_action => { const v = await roomVersion(); await me(duc); return rpc('command_competition_room', { p_room_id: cupRoom, p_version: v, p_command_id: randomUUID(), p_action }); };
 await inRoom({ type: 'lineup', players }); const game = await inRoom({ type: 'start' }); ok(game.game_id, 'tournament Game is running');
 const cancel = (name, id = tid) => rpc('cancel_tournament_as_platform', { p_id: id, p_confirm_name: name, p_reason: WHY });
 await sa(); await reject(cancel('Cúp Mùa'), 'confirm_mismatch'); await cancel(' Cúp Mùa Đông '); await reject(cancel('Cúp Mùa Đông'), 'state_changed');
 eq(await op('select t.state,t.cancel_reason,r.status,r.phase_v2 from competition_tournaments t join rooms r on r.competition_tournament_id=t.id where t.id=$1', [tid]), [{ state: 'CANCELLED', cancel_reason: WHY, status: 'closed', phase_v2: 'CLOSED' }]);
 await me(duc);
 ok(['TOURNAMENT_CANCELLED', 'GRAPH_EXISTS', 'GRAPH_LOCKED'].includes(await code(tour('open_registration'))));
 await reject(tour('issue_invitation').catch(e => { throw e; }), /TOURNAMENT_CANCELLED|INVALID_SCOPE/);
 await reject(rpc('open_competition_room', { p_tournament_id: tid, p_node_id: cup.matches[0].node_id }), /TOURNAMENT_CANCELLED|STALE_MATCHUP/);
 await reject(inRoom({ type: 'result', game_id: game.game_id, winner: 'a', confirm: true }), /./);
 eq((await rpc('read_competition', { p_tournament_id: tid })).state, 'CANCELLED');
 await sa(); eq((await rpc('list_platform_targets', { p_kind: 'tournament', p_query: 'mua dong' })).items.map(i => [i.state, i.lead_name, i.count]), [['CANCELLED', 'Đức Hoàng', 2]]);
 // Community reassignment: the old lead becomes a plain member, one Community per lead.
 await reject(reassign('community', cid, linh, linh), 'state_changed');
 await reassign('community', cid, linh, duc);
 await me(duc); let snap = await rpc('read_community', { p_community_id: cid });
 eq([snap.my_role, snap.owner_id, snap.members.find(m => m.user_id === linh).role, snap.members.filter(m => m.role === 'owner').length], ['owner', duc, 'member', 1]);
 await me(linh); const cid2 = await rpc('create_community', { p_command_id: randomUUID(), p_settings: settings('Hội Hai') });
 await sa(); await reject(reassign('community', cid2, linh, duc), 'already_owner');
 eq((await rpc('list_platform_targets', { p_kind: 'community' })).total, 2);
 eq((await rpc('list_platform_targets', { p_kind: 'room' })).items.every(i => i.lead_name), true);

 // ---------- Announcements and inbox ----------
 const at = minutes => new Date(Date.now() + minutes * 60000).toISOString();
 const ann = (patch = {}) => ({ title: 'Tin mới', body: 'Nội dung', level: 1, display: 'bar', audience: 'all', community_id: null, starts_at: at(-1), ends_at: at(60), link: '/tournaments', dismissible: true, ...patch });
 const save = (value, id = randomUUID(), v = 0) => rpc('save_announcement', { p_id: id, p_expected_version: v, p_value: value }).then(() => id);
 for (const [patch, error] of [[{ title: '' }, 'invalid_input'], [{ title: 'x'.repeat(81) }, 'invalid_input'], [{ body: 'x'.repeat(301) }, 'invalid_input'], [{ display: 'modal' }, 'invalid_input'], [{ audience: 'community' }, 'invalid_input'], [{ level: 4 }, 'invalid_input'],
  [{ starts_at: 'hôm qua' }, 'invalid_input'], [{ ends_at: at(-5) }, 'invalid_period'], [{ link: '//evil.example' }, 'invalid_link'], [{ link: '/\\evil.example' }, 'invalid_link'], [{ link: 'javascript:alert(1)' }, 'invalid_link'], [{ link: 'http://a.vn' }, 'invalid_link']]) {
  await sa(); await reject(save(ann(patch)), error);
 }
 const all = await save(ann({ title: 'Cho mọi người' })); await save(ann({ title: 'Đã đăng nhập', audience: 'signed_in' })); await save(ann({ title: 'Cho Admin', audience: 'admins' }));
 await save(ann({ title: 'Cho Hội', audience: 'community', community_id: cid })); const later = await save(ann({ title: 'Hẹn giờ', starts_at: at(30) }));
 const titles = async () => (await rpc('read_app_inbox')).announcements.map(a => a.title).sort();
 await as(db, null, 'anon'); eq(await titles(), ['Cho mọi người']);
 await me(late); eq(await titles(), ['Cho mọi người', 'Đã đăng nhập']);
 await me(mai); eq(await titles(), ['Cho Hội', 'Cho mọi người', 'Đã đăng nhập'].sort());
 await me(ids.owner); eq(await titles(), ['Cho Admin', 'Cho mọi người', 'Đã đăng nhập'].sort());
 await rpc('mark_inbox_read', { p_announcements: [all, randomUUID()], p_notifications: [] });
 eq((await rpc('read_app_inbox')).announcements.find(a => a.id === all).read, true);
 await sa(); await reject(save(ann(), later, 5), 'state_changed'); await save(ann({ title: 'Hẹn giờ sửa', starts_at: at(40) }), later, 1);
 eq((await rpc('list_announcements')).find(a => a.id === later).state, 'scheduled');
 await rpc('stop_announcement', { p_id: all }); await reject(rpc('stop_announcement', { p_id: all }), 'announcement_ended'); await reject(save(ann(), all, 2), 'announcement_ended');
 await as(db, null, 'anon'); eq(await titles(), []); await reject(rpc('mark_inbox_read', { p_announcements: [], p_notifications: [] }), /permission denied/);
 // Nobody can mark somebody else's notice.
 const foreign = (await op('select id::int from platform_notifications where user_id=$1 and read_at is null limit 1', [linh]))[0].id;
 await me(mai); await rpc('mark_inbox_read', { p_announcements: [], p_notifications: [foreign] });
 eq((await op('select read_at from platform_notifications where id=$1', [foreign]))[0].read_at, null);
 eq((await asSuper('list_admin_audit', { p_query: 'dong phong', p_area: 'mod' })).total, 3);
 ok((await rpc('list_admin_audit', { p_query: 'trong database' })).total > 0, 'SQL Editor role changes are visible');
 ok((await op('select count(*)::int n from admin_audit where length(summary)=0'))[0].n === 0);
 console.log(`PASS: ${checks} platform admin assertions.`);
} finally { await cluster.stop(); }
