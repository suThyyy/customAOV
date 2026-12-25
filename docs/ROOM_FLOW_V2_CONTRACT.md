# Room flow v2 contract (migration 10)

`db/migrations/20261210_10_room_flow_v2.sql` adds the Host commands the Room flow mock needs (decisions A–M in base-workspace `docs/project/GAP.md`). **Applied to Supabase on 2026-12-11** (see RELEASE_10_12.md), after the approved order 01–07 → 09 → 08. It must run as `postgres`.

Every command takes `(p_room_id, p_version, p_command_id, …)`, is Host-only through `room_v2_lock`, fails with `40001` on a stale version, and replays by `command_id` (a different payload under the same id fails with `COMMAND_PAYLOAD_MISMATCH`). All are granted to `authenticated` only.

## New commands

| RPC | Allowed when | Effect |
|---|---|---|
| `set_room_visibility_v2(…, p_visibility)` | Room open | `public` or `private` (E) |
| `set_room_format_v2(…, p_room_mode, p_best_of)` | No running Series | NORMAL (best_of null) or COMPETITIVE 1/3/5/7. MATCH_COMPLETE ↔ SERIES_COMPLETE follow the mode; a Room with no played Game returns to OPEN (B/C) |
| `upgrade_series_best_of_v2(…, p_best_of)` | COMPETITIVE Series running | Raise to 3/5/7 only, score kept (D) |
| `cancel_game_v2(…, p_game_id)` | IN_GAME | Sets `ended_at` and `cancelled_at`, no winner, prepares the next Game with the same 10 players and teams (M) |
| `abort_series_v2(…)` | COMPETITIVE, BETWEEN_GAMES or PREPARING, no running Game | Series `complete`, `aborted`; selected players go back to waiting in order |
| `prepare_next_series_v2(…, p_keep_players)` | SERIES_COMPLETE | `true` keeps last Game's 10 players and teams; `false` takes the next 10 from the queue (I) |
| `requeue_room_member_v2(…, p_member_id)` | OPEN or PREPARING | Member goes to the back of the queue; first waiting player fills the slot without a team (J/H) |
| `set_game_lobby_code_v2(…, p_game_id, p_code)` | IN_GAME | 1–20 letters/digits; empty clears it |
| `rotate_normal_match_v2(…, 'requeue')` | NORMAL, MATCH_COMPLETE | New action: players of the last Game go to the back, waiting players play first (H) |

## New reads

- `read_game_lobby_code_v2(p_game_id)` returns `{game_id, code, previous_code}`. Only the Host and the 10 players of that Game can read it; `code` is shown only while the Game runs; `previous_code` (latest code of another Game, for "Dùng lại") is Host-only. The code is never in `read_room_state_v2`.
- `read_room_invite_preview_v2(p_invite_code)` returns `room_id`, `room_name`, `room_mode`, `best_of`, `play_style`, `visibility`, `status`, `phase`, `host_name`, `active_members` and `my_status`. It never returns members, user ids, lobby codes, or the invite code. Originally permanent accounts only in migration 10 (K); migration 31 (`db/migrations/20261225_31_guest_invite_preview.sql`, HUY-102) keeps the same `STABLE SECURITY DEFINER` signature and `search_path = pg_catalog, public`, grants `EXECUTE` to `anon` and `authenticated` (`PUBLIC` and `service_role` revoked), and lets guests (`anon` and anonymous-auth sessions) read the preview by invite code with `my_status = null`. Permanent accounts receive the same result as before (including their `active`, `left`, or `kicked` status). Null, blank, unknown, or legacy v1 codes raise `P0002` (`Room not found`). Works for public, private, and closed v2 rooms and is not gated by platform maintenance or feature switches; all other room read, discovery, join, and command RPCs remain denied to `anon`.

## Changed behavior

- `create_room_v2` adds the Host as the first member and first in the queue (L).
- `confirm_game_result_v2`: Match ID is optional; blank is stored as `NULL` (F).
- `admin_correct_game_match_id` accepts `p_expected_match_id = NULL` to add an ID to a Game confirmed without one. Cancelled Games cannot be corrected.
- `read_room_history_v2` hides cancelled Games. `read_room_state_v2` still returns them with `cancelled_at` set, so clients must skip them when showing the score.
- `game_no` may go above 7 because cancelled Games consume a number; the BO win rule is unchanged.

## Verification

`npm run test:room-flow` (106 assertions on disposable PostgreSQL) covers happy paths and rejections for migration 10: non-host, anon, service_role, stale version, replay and payload mismatch, wrong phase, invalid values, lobby code privacy and immutability of confirmed and cancelled Games. `npm run test:guest-invite-preview` verifies migration 31 preflight/postflight, guest (`anon` and anonymous-auth) and permanent-account preview behavior, private/closed/kicked/error cases, and continued `anon` denial on other room RPCs.
