// Local embedded PostgreSQL 17 (PGlite) harness for HUY-67/68 server sync job.
// Reuses the Case 2 base schema, adds a minimal local Vault stub and prod's
// series_one_started_unconfirmed_game partial unique index, applies 0003 +
// 20261224_01 + 20261224_02, then runs huy67_sync_job_seed_test_rollback.sql
// (BEGIN ... ROLLBACK, no persistence).
// Usage (from customaov-platform, where @electric-sql/pglite is installed):
//   node "D:\DH\LIQI\customAOV\db\verification\huy67_sync_job_pglite_harness.mjs"
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const { PGlite } = createRequire(path.join(process.cwd(), 'package.json'))('@electric-sql/pglite')
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const db = new PGlite()
await db.waitReady

const case2Harness = readFileSync(`${ROOT}/db/verification/huy67_case2_pglite_harness.mjs`, 'utf8')
const baseSchema = case2Harness.match(/const baseSchema = `([\s\S]*?)`/)[1] + `
-- Prod parity: competition_tournaments.name exists on Production.
ALTER TABLE public.competition_tournaments ADD COLUMN IF NOT EXISTS name text;
ALTER TABLE public.competition_tournaments ADD COLUMN IF NOT EXISTS state text;
ALTER TABLE public.series_games ADD COLUMN IF NOT EXISTS confirmed_by uuid;
-- Prod parity: only one started+unconfirmed game per series.
CREATE UNIQUE INDEX IF NOT EXISTS series_one_started_unconfirmed_game
  ON public.series_games (series_id) WHERE (ended_at IS NULL);
-- Local stub for prod's pgcrypto extension (installed in schema "extensions").
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE FUNCTION extensions.gen_random_bytes(n int) RETURNS bytea
LANGUAGE sql VOLATILE AS $$
  SELECT substring(sha256(convert_to(gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')) FROM 1 FOR n)
$$;
-- Local Vault stub (prod uses supabase_vault 0.3.1 with pgsodium encryption).
CREATE SCHEMA IF NOT EXISTS vault;
CREATE TABLE vault.secrets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text UNIQUE,
  description text,
  secret text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz
);
CREATE VIEW vault.decrypted_secrets AS
  SELECT id, name, description, secret AS decrypted_secret, created_at, updated_at FROM vault.secrets;
CREATE FUNCTION vault.create_secret(new_secret text, new_name text DEFAULT NULL, new_description text DEFAULT '')
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_id uuid;
BEGIN
  INSERT INTO vault.secrets (secret, name, description) VALUES (new_secret, new_name, new_description) RETURNING id INTO v_id;
  RETURN v_id;
END $$;
CREATE FUNCTION vault.update_secret(secret_id uuid, new_secret text DEFAULT NULL, new_name text DEFAULT NULL, new_description text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  UPDATE vault.secrets
  SET secret = COALESCE(new_secret, secret),
      name = COALESCE(new_name, name),
      description = COALESCE(new_description, description),
      updated_at = now()
  WHERE id = secret_id;
END $$;
`

const sql0003 = readFileSync(`${ROOT}/db/migrations/20261222_01_game_match_history_v1.sql`, 'utf8')
  .replace(/DO\s*\r?\nBEGIN[\s\S]*?END ;\s*/, '')

const steps = [
  ['base schema + local vault stub', baseSchema],
  ['0003 migration (local replay)', sql0003],
  ['Case 2 migration', readFileSync(`${ROOT}/db/migrations/20261224_01_game_match_history_case2.sql`, 'utf8')],
  ['Sync job migration', readFileSync(`${ROOT}/db/migrations/20261224_02_match_history_sync_job.sql`, 'utf8')],
  ['sync job seed test (rollback)', readFileSync(`${ROOT}/db/verification/huy67_sync_job_seed_test_rollback.sql`, 'utf8')],
]

let failed = false
for (const [label, sql] of steps) {
  try {
    const parts = label.startsWith('base schema') || label.includes('seed test')
      ? [sql]
      : sql.split('--> statement-breakpoint')
    let lastRes = []
    for (let i = 0; i < parts.length; i++) {
      try {
        lastRes = await db.exec(parts[i])
      } catch (err) {
        throw new Error(`${err.message} (statement #${i + 1}: ${parts[i].trim().slice(0, 140).replace(/\s+/g, ' ')})`)
      }
    }
    console.log(`[OK] ${label}`)
    if (label.includes('seed test')) {
      for (const r of lastRes) {
        if (!Array.isArray(r.rows)) continue
        for (const row of r.rows) {
          console.log(`${row.ok ? 'PASS' : 'FAIL'}  ${row.step}  ${JSON.stringify(row.detail)}`)
          if (!row.ok) failed = true
        }
      }
    }
  } catch (err) {
    console.error(`[FAIL] ${label}:`, err)
    failed = true
    break
  }
}

await db.close()
if (failed) process.exit(1)
