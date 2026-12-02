# Phase B — Backend separation (local review)

> Final PO-approved closeout now authorizes scoped commits, cleanup-branch push and a Draft PR to dev, with no merge or deployment. Earlier uncommitted statements below describe the pre-approval checkpoint. Fresh Node35/PGlite BO3/5/7 checks PASS. Native runtime/private fixtures remain BLOCKED. Validate the combined PR tree; the commit boundaries are for review and are not independently releasable. Exact commit and PR evidence belongs to the Draft PR.

## Checkpoint and scope

Phase A local checkpoint: `570454b313f328420baeb7c797ad4db901d9bb5c`. Branch: `chore/post-release-cleanup-be`. Phase B source changes remain uncommitted; no push, merge, deployment or database operation.

The PO retired the old browser application and standalone Fastify API. Backend owns Supabase SQL/RPC/RLS/security and verification. Fastify is not moved here. Frontend owns React, client SDK integration, Mock and website deployment.

## Final tracked layout

```text
customAOV/
  README.md
  package.json / package-lock.json       verification only
  db_script.sql                         historical canonical baseline
  db/
    migrations/                         deployed SQL preserved byte-for-byte
    verification/
    legacy/fastify/                      historical Drizzle archive; never apply
  tests/
    helpers/
    *.test.js                           six migration/security files
    *.postgres.mjs / *.cjs               disposable regression runners
  docs/
    ARCHITECTURE_SEPARATION.md
    ADMIN_RESULT_CORRECTION_RUNBOOK.md
    ...                                 historical audits/release references retained
```

Ignored local files, env, dependencies and user data may still exist. Untracked `todo.md` is preserved exactly and is not a release file.

## Website retirement and recovery

29 tracked files were removed: 19 browser resources, one retired UI specification, eight browser/client unit test files, and the browser smoke harness. Original source is recoverable from the Phase A checkpoint above. Last released website main commit: `8b4e60a8885ad56e92f96e956c08f4018ee2c51b`.

GitHub Pages publishing is **not disabled** here. Existing hosted artifacts can continue serving `https://suthyyy.github.io/customAOV/`. A repository administrator must separately retire Pages, verify the URL no longer serves a usable product site, and address inbound links. No source workflow was changed. External consumers of old JavaScript APIs are not proven absent; they must migrate to the React application/Supabase contracts.

Removed-file SHA-256 inventory (original bytes):

```text
61cf8f028606d07adff1f6c3ac48399b2eb801443a9e02110ddb148f40dc9cd4  index.html
6fe375645d8a1d56512e07c8c18dccf30da710bf18c5efb5283f5532fea11f33  auth-test.html
9213000938c92478b45c78ddbd799ca58c2936d61c11d6d7b2781729b7fd2aca  css/room.css
9181d47398b4141c54c30593a69d5103739c6e4df5963d93f5a144262f7a1bf0  css/style.css
6354507f0c134b338a4e4081b99e0aeb44171dc60e9db70a083e53b45258651a  assets/arena-battleground.png
45155baa7dbed0bb24efca3772aed7c47a9f637bee877ab037527feabcab5f91  nhac-xo-so.mp3
ded015d147e11e57619351543eb3389bd8f484e130f5a7e746d3e45367e7aa00  data/members.json
4a5010ce0a6c1b009c986cb34606aaa9abe890c7d1a86375a3f8068f4939585d  firebase-rules.json
5846fee4dd086de2bc523c8e527d413702364e6eeb2f0c12fe45ed8d4cb151f8  script.js
b8bb8f9f1fd7c9dbe740acba533eb76e712f8853e9830562aaae0701cbbf4690  auth-ui.js
02c4df0a814b21152a231ffb81ec257ce6ad12d9f528b0b2038de84f7d10eee8  profile-ui.js
2c26a722f3bd22b8940be4cb3d76fecbca2350027767806dca5fd72ed40bac96  room-ui.js
a5f330b1d12084dd2689cda47e1b561dd32f288bcf4a34e44f4f3243625dc88b  room-controller.js
6e1ac001f0ceb3c5735dfbed8a9a3f56c35d4999a577b5525753074d8eea94e2  room-api-core.js
66d901193b2ad51bf7daa5d73b0d4015ec3c5f4533173a54e280da0f0ccd312e  roomApi.js
8525f29987f6dc31bd6558a5f8774323528445af464bf454d301282ea112a63f  supabaseAuth.js
363b1e3b0ee70ae64ab01e795bdfaac54f1ca49c3208fbe6e0a05ed3501c9c77  supabaseProfile.js
d79af4ff9cdfeadeb5972c69e9bf633a2720f7ecf0ca685fc02dd86a1d6534a5  auth-integration.js
764a435b1367d2b47cbf43a490f035236fbb7029ccad19769ac97f6cee282f28  randomizer-core.js
3d4bad8d2d5e87dca28ea1bbf01a930452dc61fa6d6da2d7ad283bfca2558c5e  thiet-ke-boc-tham-lien-quan-v2.md
502a7b6a501224576a6fcea6cc9662364b290f95ab080f3b216e8218f84a38b2  tests/auth.test.js
4fbd4480818b02459a983ba47fadf333955da4a7bbff41e54ae6409ba18a64ae  tests/auth-integration.test.js
7acae79f3de7dcb5a04a7b845aec8ac918a12f262883fa98f92c44642be6dc00  tests/profile-ui.test.js
af5dcfeaafa8bfa86d617b956306a24bb099c80a29d35c355d49fd15ba46c4e7  tests/profile-api.test.js
466c0311ec19bc297d350ef1738fc0e96ad08d8f1e207b191911a72d68fb8606  tests/randomizer.test.js
b3264be2dacb8763fa1a5c3cdbb20ab82fee2dae97ab5a57d52691aa39881d46  tests/room-ui.test.js
bab4b85c889020662576ffd9c7dd1c85abaa94409f50f10ae7a5d2b6e4e0e600  tests/room-api.test.js
1270127b8024f50dd859dcc340b9252c7e168566f98d318b1b3ffb34d0a3237c  tests/room-integration.test.js
ff663760166ddcfa0deb65751da16112b41d26f400032515b5a29586b4455bfd  tests/room-browser-smoke.mjs
```

## Independent verification dependencies

Backend owns pinned `pg` and `@electric-sql/pglite`; optional `embedded-postgres` is declared only for the existing concurrency harness. All runners resolve from this repository instead of Frontend node_modules. No assertions or SQL were weakened.

Executed install: `npm install --ignore-scripts --omit=optional --no-audit --no-fund`. No new PostgreSQL server/native runtime was installed. Future reviewers should use `npm ci --ignore-scripts --omit=optional` unless native runtime installation is separately approved.

## Validation evidence

| Gate | Result | Evidence |
| --- | --- | --- |
| Backend Node assertions | PASS | 35 tests; six migration/security test files |
| PGlite Phase 3 regression | PASS | BO3/5/7 with Backend-owned dependency |
| Native foundation | BLOCKED | HUY31_PG_BIN unset; command stops before database creation |
| Native admin correction | BLOCKED | same unavailable complete PostgreSQL runtime |
| Native Room Modes/audit/live parity | BLOCKED | runtime plus required private metadata/fingerprint fixtures unavailable; not replaced with PGlite PASS |
| Native concurrency | BLOCKED | optional embedded-postgres not installed; no runtime installation authorized |
| Supabase Auth/PostgREST/Realtime E2E | NOT RUN | no Production mutation, no Supabase Local runtime |
| New CI/deployment | NOT RUN | no push or deployment |

35 is deliberately lower than the old 115: 80 retired browser/client assertions were removed with their retired source. Surviving database/security assertions are preserved.

## SQL and archive safety

All 27 canonical SQL file bytes and nine approved Room Modes migration checksums must match the pre-Phase-B snapshot. Already-applied rollout remains **01–07 → 09 → 08**; never replay through npm, CI or archive scripts.

Historical Fastify Drizzle files are copied byte-identically to `db/legacy/fastify/`; its `SHA256SUMS` covers nine original files (three SQL, four metadata JSON, original README, template). This is a separate retired database schema, not a native Supabase ledger. There is no data export or migration of real user data.

## Proposed later commit boundaries

1. Backend verification dependency ownership and resolver changes.
2. Retire website/client tests and update Backend documentation.
3. Add immutable historical Drizzle archive and integrity manifest.

Review all Phase B changes before committing. Do not include `todo.md`, env, logs, private exports or generated outputs. Native DB and external Pages retirement remain explicit follow-up gates.
