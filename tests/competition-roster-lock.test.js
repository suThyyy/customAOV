// Source-only verification. The SQL fixture covers runtime behavior separately.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { createHash } = require('node:crypto');

function migration(n) {
  const dir = 'db/migrations/';
  const paths = readdirSync(dir).filter(f => f.includes('_' + n + '_'));
  assert.equal(paths.length, 1);
  return readFileSync(dir + paths[0], 'utf8').replaceAll('\r\n', '\n');
}

const source = [14, 16, 17, 18, 19].map(migration).join('\n');
const snapshots = migration(20);
const lock = migration(21);
const digest = body => createHash('md5').update(body.trim()).digest('hex');
const functions = new Map();
const edits = /\('public\.(\w+)\([^']*\)','([a-f0-9]{32})','([a-f0-9]{32})',[a-z,]+\s*array\[(.*?)\]\)/gs;

for (const [, name, before, after, changes] of lock.matchAll(edits)) {
  const start = source.indexOf('create function public.' + name + '(');
  assert.notEqual(start, -1);
  let body = source.slice(start).match(/as \$\$(.*?)\$\$;/s)[1];
  for (const [, target, needle, replacement] of snapshots.matchAll(
    /\('public\.(\w+)\([^']*\)',\$anchor\$(.*?)\$anchor\$,\s*\$anchor\$(.*?)\$anchor\$\)/gs
  )) {
    if (target === name) body = body.replaceAll(needle, () => replacement);
  }
  const original = body;
  for (const [, needle, replacement] of changes.matchAll(/\[\$src\$(.*?)\$src\$,\$src\$(.*?)\$src\$\]/gs)) {
    assert.ok(body.includes(needle), name + ' missing anchor ' + needle);
    body = body.replaceAll(needle, () => replacement);
  }
  functions.set(name, body);
  test(name + ' matches the baseline and resulting definition in migration 21', () => {
    assert.equal(digest(original), before);
    assert.equal(digest(body), after);
    assert.notEqual(before, after);
  });
}

test('the lock follows readiness and reuse checks and precedes creating the Room', () => {
  assert.equal(functions.size, 7);
  const open = functions.get('open_competition_room');
  assert.match(open, /MATCH_NOT_READY.*return existing_room\.id.*competition_freeze_rosters\(t\.id\).*insert into public\.rooms/s);
  const command = functions.get('command_competition');
  const config = /elsif op='configure_match'.*?else raise exception 'UNKNOWN_COMMAND'/s;
  assert.equal(command.match(config)[0], source.match(config)[0]);
});

test('Room reads, lineup, START and cleanup use the same eligibility source', () => {
  for (const name of ['command_competition_room', 'read_competition_room']) {
    const body = functions.get(name);
    assert.doesNotMatch(body, /public\.competition_team_members/);
    assert.match(body, /public\.competition_eligible\(t.id,m.team_a,m.team_b\)/);
  }
  const progress = functions.get('competition_progress');
  assert.match(progress, /from public\.competition_eligible\(t.id,winner\)/);
  assert.match(progress, /where tournament_id=t.id and r.roster_locked_at is null/);
});

test('SQL suite requires explicit isolation, unique cases and rollback', () => {
  const fixture = readFileSync('db/verification/competition_roster_lock_tests.sql', 'utf8');
  const cases = [...fixture.matchAll(/'(L\d+)'/g)].map(m => m[1]);
  assert.equal(cases.length, 32);
  assert.equal(new Set(cases).size, cases.length);
  assert.match(fixture, /current_setting\('competition.test_database',true\) is distinct from 'isolated'/);
  assert.doesNotMatch(fixture, /^\s*set local competition\.test_database/im);
  assert.match(fixture.trim(), /rollback;$/i);
});
