# Community contract (migrations 11–12)

`db/migrations/20261210_11_community_core.sql` and `db/migrations/20261210_12_community_event_rooms.sql` implement the Community MVP from base-workspace `docs/project/COMMUNITY_SCOPE.md` (decisions 1–16). JSON keys match `base-frontend-web/src/api/communityTypes.ts`. **They are local only.** Applying them to Supabase needs a separate Owner approval, after 01–07 → 09 → 08 → 10. They must run as `postgres`.

All Community tables have RLS on and no grants for `anon`, `authenticated` or `service_role`; every read and write goes through the SECURITY DEFINER RPCs below (`search_path=pg_catalog,public`). Anonymous Auth sessions count as signed out.

## RPCs

| RPC | Granted to | Who may call | Returns |
|---|---|---|---|
| `list_communities()` | anon, authenticated | Everyone | `CommunitySummary[]` of non-deleted Communities, oldest first. Signed-out callers get `my_role`, `my_request`, `my_invite_id`, `open_room_id` = `null` |
| `read_community(p_community_id uuid)` | anon, authenticated | Everyone | `CommunitySnapshot` (visibility below) |
| `create_community(p_command_id uuid, p_settings jsonb)` | authenticated | Approved platform organizer or admin (else `not_organizer`) that owns no Community | `uuid`: the new Community id, equal to `p_command_id` |
| `command_community(p_community_id uuid, p_expected_version int, p_command_id uuid, p_action jsonb)` | authenticated | Per action (table below) | `void` |
| `search_invitable_users(p_community_id uuid, p_query text)` | authenticated | Owner, admin | `CommunityPerson[]`, at most 10, by name; members and anonymous accounts excluded |
| `open_event_room(p_event_id uuid, p_command_id uuid)` | authenticated | See "Event Rooms" | `uuid`: the Room id |

`p_settings` is `CommunitySettings` and `p_action` is `CommunityAction` (`type` discriminator, snake_case fields). Unknown `type`, wrong JSON types or values over `COMMUNITY_LIMITS` fail with `invalid_input`. Strings are trimmed before the length check.

### Versions and retries

- `version` starts at 1 after creation and increases by 1 on every successful command and on `open_event_room` when it opens a Room.
- `command_community` checks receipts before the version: the same `p_command_id` with the same actor, action and expected version returns without changes. The same id with a different payload fails with `command_mismatch`.
- A different version fails with `stale_version` (SQLSTATE `40001`).
- `create_community` replays the same way (the Community id is the command id), so the client must send a fresh UUID per new Community.

## Actions

| `type` | Who | Rules |
|---|---|---|
| `update_settings` | owner, admin | Name 1–80, description ≤500, rules ≤2000, `join_mode` open/approval/invite, `moderated` |
| `delete_community` | owner | `confirm_name` must equal the current name exactly (after trim). Soft delete; the owner may then own a new Community |
| `join` | non-member | `join_mode='open'` only, else `join_mode` |
| `request` | non-member | `join_mode='approval'` only. One pending request; a new one is allowed after rejection or cancel |
| `cancel_request` | requester | Pending request required |
| `leave` | member, admin | The owner gets `owner_must_transfer` |
| `decide_request` | owner, admin | `request_id`, `approve` |
| `invite` | owner, admin | Permanent account, not a member, no pending invite |
| `revoke_invite` | owner, admin | Pending invite of this Community |
| `respond_invite` | invited account | `accept=true` joins in **every** join mode, including approval |
| `set_role` | owner | `role` admin/member; never the owner |
| `transfer_owner` | owner | Target is a member who owns no other Community; the old owner becomes admin |
| `set_tier` | owner, admin | `tier` 1–5 or `null` |
| `kick` | owner, admin | Owner never; admins kick plain members only (`not_owner`); never yourself |
| `create_post` | member | Body ≤2000. `announcement` only for owner/admin and is auto-pinned. In a `moderated` Community plain members' posts start `pending` |
| `moderate_post` | owner, admin | `approve`/`reject` pending (reject deletes), `hide`/`unhide`, `pin`/`unpin`, `delete`, `dismiss_reports`. Wrong state: `invalid_state` |
| `report_post` | member | Published posts; reason ≤200. Reporting again replaces the reason |
| `like_post` | member | Published posts; `like=true/false`, idempotent |
| `comment` | member | Published posts; body ≤500 |
| `delete_comment` | comment author, owner, admin | |
| `create_event` | owner, admin | `CommunityEventInput`; `host_id` must be a member (`target_not_member`) |
| `update_event`, `cancel_event` | owner, admin | Not after the Room is opened or the event is cancelled (`event_closed`) |
| `rsvp` | member | `kind` going/reserve/none. Changing kind re-registers at the back. Frozen once the Room is opened (`event_closed`) |

Leaving or being kicked removes the member's RSVPs on events whose Room is not open yet.

## Snapshot visibility (`read_community`)

- Non-members (and signed-out callers): summary fields, `rules`, `moderated`, `version`, the owner, and only the next upcoming `scheduled` event with empty `going`/`reserve`. `members`, `posts`, `sessions`, `requests`, `invites` are `[]`; `open_room_id` is `null`.
- Members: everything, except `requests` and `invites` are `[]` for plain members; `pending` posts are visible to owner/admin and their author; `hidden` posts only to owner/admin; `reports` contain every undismissed report for owner/admin, otherwise only the caller's own.
- `people` lists every user id that appears anywhere in the returned snapshot.

Field sources:

- `CommunityPerson`: `display_name` = `profiles.display_name` (fallback in-game name); `handle` = `game_profiles.ingame_name` (fallback display name, then the first 8 characters of the id), because profiles have no handle column; `rank` = `game_profiles.current_rank`; `lane` = first entry of `game_profiles.main_roles`.
- `members` order: owner, admins, members, then join time. `posts` order: pinned first, then newest.
- `events_this_month`: non-cancelled events whose `starts_at` is in the current calendar month in `Asia/Ho_Chi_Minh`.
- `open_room_id`: for members, the Room of this Community's most recent event whose Room is still open.
- `my_request`: status of the caller's latest request if it is `pending` or `rejected`, else `null`.
- Event `status`: `cancelled` if cancelled; `finished` once its linked Room is closed; otherwise `scheduled`.
- `sessions`: non-cancelled events with a Room that is closed or has at least one confirmed Game, newest first. `games` are the Room's Games with `ended_at` and a winner, not cancelled, numbered `game_no` 1..n across the Room (cancelled Games skipped). `winner` `a`→`blue`, `b`→`red`. `blue`/`red` are user ids of account members in slot order; Host-added guests are left out. `played_at` is the first counted Game's start, else the event start.

## Event Rooms

`open_event_room` locks the Community and the event row, so concurrent callers get the same Room.

- Allowed: Community owner and admins at any time; the event host and members with an RSVP from 15 minutes before `starts_at` (`too_early` before that). Others: `not_member` or `not_registered`.
- If the event already has a Room, that Room id is returned (any `p_command_id`).
- Otherwise it creates a Room Modes v2 Room with id `p_command_id`: Host = event host, name = event name, `single` → NORMAL (`best_of` null), `boN` → COMPETITIVE `best_of` N, `visibility='private'`, `play_style='fun'`, `allocation_mode='tier'`, phase `OPEN`, `rooms.community_event_id` = event id. The queue is the Host first, then `going` and then `reserve` in RSVP order (Host not repeated), at most 50 entries, so `prepare_game_v2` puts the first 10 into Game 1. A Room receipt (`operation='create'`) is written and `community_events.room_id` is set.
- Recurring events: next week's event (same name, weekday/time, format, host, note, `recurring`, no RSVPs) is created unless it already exists.
- `create_room_v2` is unchanged and still requires an approved organizer role.

`require_room_organizer(p_room_id)` is redefined (same signature and ACL): the Host of a Room with `community_event_id` set passes for **that Room only**, without a platform role. Every v2 Host command (prepare, lineup, start, confirm, cancel, close, add player, migration 10 commands…) therefore works for a plain-account event host. Normal Rooms and `require_room_organizer(null)` (creation) keep the organizer requirement. The frontend recognises an event Room by `room.community_event_id` in `read_room_state_v2`.

## Error codes

Raised as the exception message (`error.message`):

`not_authenticated`, `not_found`, `not_member`, `not_manager`, `not_owner`, `already_owner`, `already_member`, `already_requested`, `already_invited`, `join_mode`, `stale_version` (SQLSTATE 40001), `command_mismatch`, `invalid_input`, `invalid_state`, `target_not_member`, `cannot_target_owner`, `owner_must_transfer`, `event_closed`, `not_registered`, `too_early`.

`open_event_room` can also fail with the existing Room code `ROOM_MODES_V2_NOT_READY`. Calls by `anon` to authenticated-only RPCs fail with PostgreSQL `permission denied`.

## Verification

`npm run test:community` (141 assertions on disposable PostgreSQL, migrations 01–07 → 09 → 08 → 10 → 11 → 12) covers every RPC and action with success and rejection cases: wrong role, wrong join mode, stale version, duplicate command id, payload mismatch, too early, second owned Community, non-member and signed-out reads, RLS/grants, concurrent `open_event_room`, plain-account event host starting, confirming, cancelling and closing, plain accounts still unable to create or command normal Rooms, and derived `status`/`sessions`.
