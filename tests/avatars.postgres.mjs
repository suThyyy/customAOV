import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { ids, migration, startLocalPostgres, bootstrap, as } from './helpers/huy31-local-postgres.mjs';

const cluster = await startLocalPostgres();
const db = cluster.db;
const check = async (stage, release = 29) => {
 const rows = (await db.query(readFileSync(new URL(`../db/verification/release_${release}_${stage}.sql`, import.meta.url), 'utf8'))).rows;
 assert.deepEqual(rows.filter(row => !row.ok), [], `${release} ${stage}`);
};
const upload = name => db.query("insert into storage.objects(bucket_id,name) values('avatars',$1)", [name]);
const file = id => `${id}/${randomUUID()}.jpg`;
const read = async list => (await db.query('select public.read_avatars($1) v', [list])).rows[0].v;
const setAvatar = async (id, value) => { await as(db, id); await db.query('update public.profiles set avatar_url=$1 where id=$2', [value, id]); };
try {
 await bootstrap(db);
 await as(db, null, 'postgres');
 await db.query('alter table auth.users add column if not exists email_confirmed_at timestamptz');
 // Only what the migration touches; hosted Storage adds its own API on top.
 await db.query(`create schema storage; grant usage on schema storage to anon,authenticated;
  create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
  create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text references storage.buckets,name text,unique(bucket_id,name));
  alter table storage.objects enable row level security; grant all on storage.objects to anon,authenticated;
  grant select,update(avatar_url) on public.profiles to authenticated;`); // As hosted: a column grant plus own-row RLS.
 const names = readdirSync(new URL('../db/migrations/', import.meta.url)).filter(n => n >= '20261130' && n < '20261225').map(n => n.slice(0, -4)).sort();
 // Production order: 09 was applied before 08.
 const nine = names.indexOf('20261201_09_admin_result_correction'); const [correction] = names.splice(nine, 1);
 names.splice(names.indexOf('20261130_08_room_modes_activation'), 0, correction);
 for (const name of names) {
  const sql = migration(name).replace(/select public\.competition_assert_core\((true)?\);/, 'select true;');
  try { await db.query(sql); } catch (error) { error.message = `${name}: ${error.message}`; throw error; }
 }
 await check('preflight');
 await db.query(migration('20261225_29_avatars'));
 await check('postflight');
 await check('preflight', 30);
 await db.query(migration('20261225_30_avatar_takedown'));
 await check('postflight', 30);

 // Uploads: own folder, exact file name, real accounts, at most five files.
 await as(db, ids.user);
 const mine = file(ids.user);
 await upload(mine);
 for (const bad of [file(ids.other), `${ids.user}/a.jpg`, `${ids.user}/${randomUUID()}.svg`, `${ids.user}/../${ids.other}/${randomUUID()}.jpg`, `${ids.user}/x/${randomUUID()}.jpg`])
  await assert.rejects(upload(bad), /row-level security/, bad);
 for (let i = 0; i < 4; i++) await upload(file(ids.user));
 await assert.rejects(upload(file(ids.user)), /row-level security/);
 await as(db, ids.user, 'authenticated', true);
 await assert.rejects(upload(file(ids.user)), /row-level security/);
 await as(db, null, 'anon');
 await assert.rejects(upload(file(ids.user)), /row-level security|permission denied/);

 // Other people can neither list nor delete them, and nobody can overwrite.
 await as(db, ids.other);
 assert.equal((await db.query('select * from storage.objects')).rowCount, 0);
 assert.equal((await db.query('delete from storage.objects')).rowCount, 0);
 await as(db, ids.user);
 assert.equal((await db.query("update storage.objects set name='x'")).rowCount, 0);
 assert.equal((await db.query('delete from storage.objects where name<>$1', [mine])).rowCount, 4);

 // Reading: codes only, for signed-in people and visitors.
 await setAvatar(ids.user, `upload:${mine}`);
 await setAvatar(ids.other, 'avatar:tuong-murad');
 const both = { [ids.user]: `upload:${mine}`, [ids.other]: 'avatar:tuong-murad' };
 await as(db, ids.owner);
 assert.deepEqual(await read([ids.user, ids.other, ids.owner, randomUUID()]), both);
 assert.equal((await db.query('select * from public.profiles where id=$1', [ids.user])).rowCount, 0);
 await as(db, null, 'anon');
 assert.deepEqual(await read([ids.user, ids.other]), both);
 assert.deepEqual(await read([]), {});
 assert.deepEqual(await read(null), {});
 await assert.rejects(read(Array.from({ length: 201 }, () => randomUUID())), /too_many/);
 for (const bad of ['https://tracker.example/a.png', `upload:${file(ids.other)}`, 'upload:x', 'avatar:../x', `upload:${mine}?x=1`, '']) {
  await setAvatar(ids.user, bad);
  assert.deepEqual(await read([ids.user]), {}, bad);
 }

 // A locked account cannot upload and its upload disappears; maintenance stops uploads.
 await setAvatar(ids.user, `upload:${mine}`);
 await as(db, null, 'postgres');
 await db.query("insert into public.app_maintenance(starts_at,minutes,started_by) values(now()-interval '1 minute',30,$1)", [ids.super]);
 await as(db, ids.other);
 await assert.rejects(upload(file(ids.other)), /row-level security/);
 await as(db, null, 'postgres');
 await db.query('delete from public.app_maintenance');
 await as(db, ids.other);
 await upload(file(ids.other));
 await as(db, ids.super);
 await db.query("select set_config('request.jwt.claims',$1,false)", [JSON.stringify({ sub: ids.super, role: 'authenticated', is_anonymous: false, aal: 'aal2' })]);
 await db.query("select public.restrict_account($1,'lock',null,'Ảnh vi phạm')", [ids.user]);
 assert.deepEqual(await read([ids.user]), {});
 await as(db, ids.user);
 await assert.rejects(upload(file(ids.user)), /row-level security/);

 // Takedown: Super Admin with a second factor only, the file goes first, then the profile.
 const superAdmin = async (aal = 'aal2') => { await as(db, ids.super);
  await db.query("select set_config('request.jwt.claims',$1,false)", [JSON.stringify({ sub: ids.super, role: 'authenticated', is_anonymous: false, aal })]); };
 const remove = (target, code, why = 'Ảnh vi phạm') => db.query('select public.remove_account_avatar($1,$2,$3)', [target, code, why]);
 const drop = async name => (await db.query("delete from storage.objects where bucket_id='avatars' and name=$1", [name])).rowCount;
 const code = `upload:${mine}`;
 for (const id of [ids.owner, ids.other]) { await as(db, id); assert.equal(await drop(mine), 0); await assert.rejects(remove(ids.user, code), /not_super_admin/); }
 await as(db, null, 'anon'); await assert.rejects(remove(ids.user, code), /permission denied/);
 await superAdmin('aal1'); assert.equal(await drop(mine), 0); await assert.rejects(remove(ids.user, code), /mfa_required/);
 await superAdmin();
 await assert.rejects(remove(ids.user, code, ' '), /reason_required/);
 await assert.rejects(remove(ids.super, code), /cannot_target_self/);
 await assert.rejects(remove(ids.user, 'avatar:tuong-murad'), /invalid_input/);
 await assert.rejects(remove(ids.user, null), /invalid_input/);
 await assert.rejects(remove(ids.user, `upload:${file(ids.user)}`), /avatar_changed/);
 await assert.rejects(remove(ids.user, code), /avatar_file_exists/);
 assert.equal(await drop(mine), 1);
 await remove(ids.user, code);
 await assert.rejects(remove(ids.user, code), /avatar_changed/);
 await as(db, null, 'postgres');
 assert.equal((await db.query('select avatar_url from public.profiles where id=$1', [ids.user])).rows[0].avatar_url, null);
 assert.deepEqual((await db.query('select before_value,after_value,reason,target_id from public.admin_audit order by id desc limit 1')).rows,
  [{ before_value: 'Ảnh tự tải', after_value: 'Ảnh mặc định', reason: 'Ảnh vi phạm', target_id: ids.user }]);
 assert.equal((await db.query("select count(*)::int n from public.platform_notifications where user_id=$1 and title='Ảnh đại diện của bạn đã bị gỡ'", [ids.user])).rows[0].n, 1);

 // Another Super Admin's pictures are out of reach.
 const second = file(ids.other);
 await db.query("insert into storage.objects(bucket_id,name) values('avatars',$1)", [second]);
 await db.query('alter table public.profiles disable trigger user');
 await db.query("update public.profiles set role='admin',role_approved_at=now() where id=$1", [ids.other]);
 await db.query('alter table public.profiles enable trigger user');
 await superAdmin();
 assert.equal(await drop(second), 0);
 await assert.rejects(remove(ids.other, `upload:${second}`), /cannot_target_super_admin/);
 console.log('PASS avatars: storage ownership, quota, public read, locked accounts, takedown');
} finally { await cluster.stop(); }
