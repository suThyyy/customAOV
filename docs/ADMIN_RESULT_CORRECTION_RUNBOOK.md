# Migration09 — Match-ID-only emergency correction

> Release closeout2026-12-01: PO confirms09 followed by08 manually applied, postflight and localhost UAT PASS. Read-only live correction/guard bodies match source and all gates are ON. Historical NO-GO/install-preflight statements below describe pre-release review; do not apply09 again. Future correction operations still require their own approved case and database operator. No actual correction was executed during closeout.

Final PO scope revision, 2026-12-01. Replaces the earlier unshipped winner-correction proposal. **No winner correction is supported.** Production08/09 not applied by this task.01–08 source preserved.

## Contract and security

`admin_correct_game_match_id(text,uuid,text,text,text)` is SECURITY INVOKER, requires database current_user=postgres, and grants no EXECUTE to PUBLIC/anon/authenticated/service_role. JWT/platform roles are not database authority. The obsolete seven-argument winner function must be absent; migration09 stops if present. No UI/request feature is added.

Exact Game UUID, expected old Match ID, replacement ID, reason10–2000 characters and independent case ID3–200 characters are required. Replacement is trimmed and1–128 characters; existing unique(source,match_id) remains authoritative. Same case/payload replays historical receipt; altered payload fails. A replay does not assert its replacement is still current after subsequent cases. Each new correction needs a new case and fresh expected ID.

Case advisory lock then Game FOR UPDATE serializes duplicate cases and competing corrections; stale concurrent cases cannot overwrite the winner. No Room/Series lock/update, no lifecycle pause, no required open Room or enabled gates. A short Game row lock can naturally contend with another update of that same Game; no global operational pause is required. All errors roll back the correction/audit atomically.

Private `admin_game_corrections` is RLS enabled, client/service access revoked. Row binds exact old/new ID, preserved winner, transaction ID, backend PID and database identities. BEFORE trigger consumes authorization during precisely one UPDATE. The only assignable field exempted is match_id. Stored generated loser is excluded from BEFORE-row comparison because PostgreSQL computes it afterward; winner remains protected. Migration checks the exact generated-loser contract before replacement. Confirmation metadata, assignments, immutable identity and all other columns remain compared. Ordinary UPDATE/DELETE of ended Games remains blocked **even with results_locked=false**.09 therefore tightens legacy result immutability before08 without changing any release gate.

Only series_games.match_id and the separate correction audit table change. Room version/phase, scores/completion, membership, Queue, preparations, lineup, snapshots, host result revisions and original confirmation provenance never change. No fake host revision is appended. Existing receipts remain original evidence. New reads source current ID from series_games; old game_result_revisions intentionally show what the Host originally reported.

## Supported confirmation evidence

- v2: ended_at, match_id, winner, confirmed_at and confirmed_by must be present.
- v1: ended_at/match_id/winner plus latest original result revision with the same winner, and matching current ID or a consumed prior administrator correction chain. Missing/inconsistent evidence is rejected; never infer confirmation solely from a UI label.
- Both support older Games, later Games/Series, NORMAL Keep/Refresh, closed Rooms and operate/create/results gates OFF. No winner/score reconciliation exists.

Independent contract inspection: read-only MCP on2026-12-01 returned actual deployed `report_series_result`, `read_game_detail_v2` and `read_room_history_v2` definitions. Legacy report requires confirmed inputs, sets ended_at and winner/Match ID atomically and appends a result revision. Detail and history select current series_games data, with revisions separate. These match the historical local contract used in tests; no player rows were collected. Unsupported old records without evidence remain blocked. No Production correction executed.

## Installation preflight and postflight — separate approval

Run `db/verification/admin_correction_preflight.sql` READ ONLY: exact deployed guard definition, enabled Game triggers, expected generated loser, existing ACL/default grants, absent09 table/new function and absent obsolete winner function. Confirm backup/recovery and exact09 checksum. Gate values may be any approved state and must remain unchanged. Review additional downstream triggers before application; no blanket trigger bypass.

09 is a new one-shot transaction, not an upgrade from the abandoned unshipped09 schema. If any old09 object exists, stop and review; do not drop evidence automatically. Apply only with separate PO approval as postgres. Afterwards run `admin_correction_postflight.sql`; require invoker function/postgres owner, no PUBLIC/client/service EXECUTE, private audit table, zero unconsumed rows and unchanged gates. Do not perform a Production correction merely as a smoke test.08 remains outside this task.

## Read-only case inspection

```sql
begin transaction read only;
select current_user,session_user;
select id,series_id,game_no,match_id,winner,ended_at,confirmed_at,confirmed_by
from public.series_games where id='<GAME_UUID>'::uuid;
select case_id,old_match_id,new_match_id,confirmed_winner,reason,
 database_operator,execution_role,corrected_at,consumed
from public.admin_game_corrections where game_id='<GAME_UUID>'::uuid
order by corrected_at,case_id;
rollback;
```

Verify external evidence and assign an independent reference. Keep human approval outside the DB: session_user/current_user may identify a shared SQL Editor role, not the individual human. Do not put credentials or unnecessary personal data in reason. Audit history is DBA-only, not exposed to ordinary clients.

## Exact invocation — future approved case only

```sql
begin;
set local lock_timeout='2s';
set local statement_timeout='30s';
select public.admin_correct_game_match_id(
 p_case_id => '<INDEPENDENT_CASE_REFERENCE>',
 p_game_id => '<GAME_UUID>'::uuid,
 p_expected_match_id => '<EXACT_CURRENT_MATCH_ID>',
 p_new_match_id => '<CORRECT_MATCH_ID>',
 p_reason => '<VERIFIED_EVIDENCE_AND_APPROVAL_REASON>'
);
commit;
```

Post-verify current match_id and exactly one consumed case, preserved winner/confirmation/assignment/roster and unchanged Room/Series. Re-read authorized Game Detail/History: new ID must be returned; original revisions retain original ID. Never edit revisions to erase a mistaken report.

On stale/collision/unsupported/evidence/permission failure: ROLLBACK, inspect and escalate. On lost response inspect case, then retry exact payload only. A subsequent mistake requires a new independently approved Match-ID-only case. Never change winner, gates, triggers, audit history or lifecycle as recovery. Trusted postgres can inherently alter SQL schema/tables; this procedure constrains supported operations and cannot protect against malicious DBA schema changes.

## FE read/cache review (source inspection only)

Frontend `src/api/roomModes.ts`: detailGameV2/historyRoomV2 invoke real RPCs each time, no persistent Supabase result cache. `RoomModesConsole.tsx` stores current history/detail in React state; detail refresh depends on game ID/Room version; subscriptions watch Room UPDATE only. This correction intentionally does not change Room version. Consequently an already-open screen can show stale ID until reload/remount or closing/reopening detail; a Room reconnect refreshes history but unchanged version alone does not rerun detail effect. No automatic push-refresh guarantee is claimed. New server reads return corrected ID, tested below. No FE modification or Admin UI was requested/implemented in this revision; a live-screen refresh improvement remains a separate FE task.

## Test evidence and second security pass

`tests/admin-correction.postgres.mjs`: **100 assertions PASS**, fresh native PostgreSQL19, including BO1/3/5/7, v1 confirmed evidence/rejection, later Games/Series, Keep/Refresh, closed Room, create/operate OFF and all gates OFF, client/service denial, direct winner/ID UPDATE denial, original host RPC correction denial, one-use authorization, repeated cases/new cases, stale values, collision rollback, explicit rollback, same-case replay and distinct-case concurrency. Full snapshot comparison proves no non-Match-ID Game or Room/Series/membership/Queue/preparation/roster/revision/gate changes. Real detail/history RPC reads return latest corrected ID. Preflight/postflight SQL execute in local fixture.

Initial test failures were corrected: Refresh fixture added Waiting players after rotation instead of before; test read used null JWT rather than authorized owner. SQL correction: generated loser before-trigger behavior fixed and guarded explicitly; no business assertion removed.

Second source security/data-integrity pass: no SECURITY DEFINER escalation; no client-settable GUC ticket; private audit consumption occurs inside trigger; exact field whitelist and preserved winner; row/case lock ordering without Room inversion; unique constraint rollback; no lifecycle writes; no winner parameter or executable obsolete signature. No separate human reviewer claimed. Review limitations: shared database identity requires external human evidence, nativePG19 is not hostedPG17, PostgREST/Realtime acceptance not run, old malformed legacy records deliberately unsupported. No Production readiness claim from local tests alone.

## Manifest and decision

Existing regression suites rerun: foundation106 assertions PASS; v2 lifecycle203 assertions PASS (original01–08 fixture); historical Phase3 BO3/5/7 PASS; concurrent final-place Join/same-version Replace PASS. These historical suites do not by themselves test09; the100-assertion new suite does. Git whitespace check PASS.

Changed files: migration09, correction test, admin preflight/postflight and this runbook.01–08 unchanged.08 checksum remains `6D7DB3B850478FE6BC67FB40A7C0C75E96E7C9D15C9D528BC213297F05987D25`.

09 SHA256: `C5F3B240EFADDC1B94CAA8961E77D99C3271B1B95275DB59F3A67EBD0CFC72F0`.

**LOCAL IMPLEMENTATION PASS / NO-GO for automatic Production rollout.** Ready for PO review of Match-ID-only mechanism; separate manual installation approval, final live trigger/ACL/generated-column preflight and recovery readiness required. No Production writes,08 activation, deploy, commit/push/merge performed.
