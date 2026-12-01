// Fresh native PostgreSQL only. No connection URL, credentials or existing database accepted.
import { createRequire } from 'node:module';
import { resolve, join, basename, sep } from 'node:path';
import { readFileSync, mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:net';

export const ids = {
 owner: '00000000-0000-4000-8000-000000000001',
 user: '00000000-0000-4000-8000-000000000002',
 other: '00000000-0000-4000-8000-000000000003',
 super: '00000000-0000-4000-8000-000000000004',
};
export const migration = name => readFileSync(new URL(`../../db/migrations/${name}.sql`, import.meta.url), 'utf8');
export const foundation = () => migration('20261130_01_game_roster_foundation');

export async function startLocalPostgres(workspace) {
 const require = createRequire(resolve(workspace, 'package.json'));
 const { Client } = require('pg');
 const pgBin = process.env.HUY31_PG_BIN;
 if (!pgBin) throw new Error('Set HUY31_PG_BIN to a complete local PostgreSQL bin directory');
 const dir = mkdtempSync(join(tmpdir(), 'customaov-huy31-'));
 const socket = createServer();
 await new Promise((ok, reject) => { socket.once('error', reject); socket.listen(0, '127.0.0.1', ok); });
 const port = socket.address().port;
 await new Promise(ok => socket.close(ok));
 // Detached postgres children on Windows must not inherit captured pipe handles.
 const native = (name, args) => execFileSync(join(pgBin, name + (process.platform === 'win32' ? '.exe' : '')), args, { windowsHide: true, stdio: 'ignore', timeout: 60_000 });
 let started = false;
 const clients = [];
 const stop = async () => {
  await Promise.all(clients.map(c => c.end()));
  if (started) native('pg_ctl', ['-D', dir, '-m', 'fast', '-w', 'stop']);
  const resolved = realpathSync(dir);
  const root = realpathSync(tmpdir());
  if (!resolved.startsWith(root + sep) || !basename(resolved).startsWith('customaov-huy31-')) {
   throw new Error('Refusing cleanup outside verified disposable temp directory');
  }
  rmSync(resolved, { recursive: true });
 };
 try {
  native('initdb', ['-D', dir, '-A', 'trust', '-U', 'postgres', '--no-locale', '-E', 'UTF8']);
  native('pg_ctl', ['-D', dir, '-l', join(dir, 'local-test.log'), '-o', `-h 127.0.0.1 -p ${port}`, '-w', 'start']);
  started = true;
  const connect = async () => {
   const c = new Client({ host: '127.0.0.1', port, user: 'postgres', database: 'postgres' });
   await c.connect(); clients.push(c); return c;
  };
  return { db: await connect(), connect, stop };
 } catch (error) { await stop(); throw error; }
}

export async function as(db, id, role = 'authenticated', anonymous = false) {
 if (!['authenticated', 'anon', 'postgres', 'service_role'].includes(role)) throw new Error('Unknown fixture role');
 await db.query('reset role');
 await db.query("select set_config('request.jwt.claims',$1,false)", [JSON.stringify({ sub: id, role, is_anonymous: anonymous })]);
 if (role !== 'postgres') await db.query(`set role ${role}`);
}

export async function bootstrap(db) {
 await db.query(`create role anon; create role authenticated; create role service_role;
 create schema auth; create schema extensions; create publication supabase_realtime;
 create table auth.users(id uuid primary key,email text,raw_user_meta_data jsonb default '{}',is_anonymous boolean default false);
 create function auth.jwt() returns jsonb language sql stable as $$select coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb$$;
 create function auth.uid() returns uuid language sql stable as $$select (auth.jwt()->>'sub')::uuid$$;
 create function auth.role() returns text language sql stable as $$select auth.jwt()->>'role'$$;
 grant usage on schema auth to anon,authenticated,service_role;
 create extension pgcrypto with schema extensions;`);
 const history = ['20261102_huy5_profiles_security','20261102_huy5_game_profiles_public_read',
  '20261103_huy8_game_uid_cooldown','20261103_huy9_open_room_security',
  '20261103_huy9_anonymous_auth_compatibility','20261103_huy10_room_api_support',
  '20261103_huy10_account_only_join','20261103_huy9_create_room_pgcrypto_hotfix',
  '20261103_huy11_room_lineup','20261104_huy11_random_mode_lineup','20261104_huy11_kick_replace_selected',
  '20261119_01_room_queue','20261119_02_room_configuration','20261119_03_series',
  '20261119_04_game_assignments','20261119_05_queue_lifecycle','20261123_01_platform_roles'];
 for (const name of history) await db.query(migration(name));
 // Fixture limitation: migration02's exact Production source export is unavailable.
 // Install its UNCHANGED authorization helper and equivalent entry guards on the
 // historical source. This is not a claim that its Production fingerprint gate ran.
 const roles = migration('20261123_02_room_role_authorization');
 const helper = roles.match(/create function public\.require_room_organizer[\s\S]*?\$\$;/)?.[0];
 if (!helper) throw new Error('Reviewed role helper missing');
 await db.query(helper);
 await db.query('revoke all on function public.require_room_organizer(uuid) from public,anon,authenticated,service_role');
 const signatures = roles.match(/foreach signature in array array\[([\s\S]*?)\] loop/)?.[1].match(/'([^']+)'/g)?.map(x => x.slice(1, -1));
 if (signatures?.length !== 17) throw new Error('Unexpected Room authorization inventory');
 for (const signature of signatures) {
  const definition = (await db.query('select pg_get_functiondef(to_regprocedure($1)) as body', [`public.${signature}`])).rows[0].body;
  const arg = signature.startsWith('create_') ? 'null::uuid' : 'p_room_id';
  const guarded = definition.replace(/\bbegin\b/i, `begin\n perform public.require_room_organizer(${arg});`);
  if (guarded === definition) throw new Error(`Cannot install fixture guard: ${signature}`);
  await db.query(guarded);
 }
 for (const [name, id] of Object.entries(ids)) {
  await db.query("insert into auth.users(id,email) values($1,$2)", [id, `${name}@example.invalid`]);
 }
 for (const name of ['owner', 'other', 'super']) {
  await db.query("select public.assign_platform_role($1,$2,'local fixture','disposable test only')", [ids[name], name === 'super' ? 'super_admin' : 'admin']);
 }
 await as(db, ids.owner);
}

export async function roomFixture(db, bo = 3, count = 12, hostPlays = false) {
 const room = (await db.query("select * from public.create_series_room('Local fixture',$1,'private','fun','random')", [bo])).rows[0];
 for (let i = 0; i < count; i++) await db.query('select public.host_add_player_to_room($1,$2)', [room.id, `Player ${i}`]);
 if (hostPlays) await db.query("select public.join_open_room($1,'Host player')", [room.invite_code]);
 await db.query('select public.prepare_next_open_room_round($1)', [room.id]);
 const selected = (await db.query('select * from public.room_current_players where room_id=$1 order by slot', [room.id])).rows;
 const lineup = selected.map((p, i) => ({ member_id: p.member_id, team: i < 5 ? 'a' : 'b', skill_mode: 'random', skill_value: null, skill_score: null }));
 await db.query('select public.save_open_room_lineup($1,$2,$3)', [room.id, await version(db, room.id), JSON.stringify(lineup)]);
 return room;
}
export async function version(db, roomId) {
 return (await db.query('select version from public.rooms where id=$1', [roomId])).rows[0].version;
}
export async function startGame(db, roomId) {
 return (await db.query('select * from public.start_series_game($1,$2)', [roomId, await version(db, roomId)])).rows[0];
}
export async function report(db, roomId, gameId, matchId, winner = 'a', correct = false) {
 return (await db.query('select * from public.report_series_result($1,$2,$3,$4,$5,true,$6)', [roomId, await version(db, roomId), gameId, matchId, winner, correct])).rows[0];
}
