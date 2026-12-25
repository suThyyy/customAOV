# Platform admin contract (migrations 24–26)

`_24_platform_admin_accounts.sql`, `_25_platform_admin_config.sql` and `_26_platform_admin_moderation.sql` (prefix `db/migrations/20261222`) back the Super Admin area `/platform-admin` of base-workspace. **Applied to Supabase on 2026-12-24** (`docs/RELEASE_24_26.md`); do not edit or rerun these files. JSON keys match `base-frontend-web/src/api/platformAdmin.ts`, `platformPublic.ts` and `src/platform/config.ts`.

Every table is RPC-only (RLS on, no client grants). Test: `npm run test:platform-admin`.

## Roles and access

| `profiles.role` | Product name |
|---|---|
| `admin` | Super Admin |
| `organizer` | Admin |
| `player` | User |

A role counts only while `role_approved_at` is set. Every admin RPC starts with `require_super_admin()`: a real sign-in, the approved role, and a session at `aal2` (TOTP). Super Admin itself is granted and removed only in the database.

## Rules enforced by triggers, for every write path

| Rule | Where | Exceptions |
|---|---|---|
| A locked account writes nothing | `a0_platform_write_guard` on every public table | `announcement_reads`, `platform_notifications` |
| During maintenance only Super Admin writes | same trigger | `confirm_game_result_v2`, `report_series_result`, `command_competition_room`, so running games can finish. New rooms, games and lineups are refused even there |
| A muted account cannot post or comment | `community_posts`, `community_comments` | |
| Switches and limits (`settings`) | rooms, communities, tournaments, broadcasts, posts, `auth.users` | Rooms of community events and tournaments ignore `room` and `open`; existing content is untouched |
| A locked community is read-only | posts, events, members, community | Leaving, removing and deleting still work; tournaments already created go on |
| A cancelled tournament is frozen | tournament, registrations, matches, lineups, rooms | |
| Audit and configuration versions are append-only | `admin_audit`, `app_setting_revisions`, `app_assets` | |

**A later migration that creates a public table must end with `select public.install_platform_write_guards();`.**

## RPCs for Super Admin at aal2

`p_reason` is 3 to 200 characters. A write that names an expected value or version fails instead of overwriting someone else's change.

| RPC | Notes |
|---|---|
| `read_platform_overview()` | Counts, open reports, communities and tournaments whose lead is locked |
| `list_platform_accounts(p_query, p_filter, p_limit, p_offset)` | Filter `all`, `admin`, `user`, `super_admin`, `restricted`; limit up to 50 |
| `read_platform_account(p_target)` | |
| `set_platform_role(p_target, p_expected_role, p_role, p_reason)` | `user` or `admin`; never self or another Super Admin |
| `restrict_account(p_target, p_kind, p_days, p_reason)` | `mute` (days null) or `lock` (1, 7, 30, null = permanent) |
| `lift_restriction(p_target, p_reason)` | |
| `remove_account_avatar(p_target, p_expected, p_reason)` | Uploaded pictures only. Delete the file through the Storage API first, otherwise `avatar_file_exists`; `avatar_changed` when the person picked another picture meanwhile |
| `create_role_invite(p_email, p_reason)` | Returns `{id, token, expires_at}`. 64 hex characters, shown once; only its sha256 is stored; one use, 7 days |
| `list_role_invites()`, `revoke_role_invite(p_id)` | |
| `read_app_config_admin(p_key)` | `settings`, `catalog`, `ui`, `gamedata`; includes the last 20 revisions |
| `apply_app_config(p_key, p_expected_version, p_value, p_reason)` | Validates the whole value, returns the new version |
| `rollback_app_config(p_key, p_expected_version, p_to, p_reason)` | Writes the old value as a new version |
| `upload_app_asset(p_mime, p_base64)` | PNG or WebP up to 1 MB, checked by signature |
| `start_maintenance(p_delay_minutes, p_minutes, p_reason)`, `stop_maintenance()` | Delay 0, 15, 30; expected length 20, 60, 180. It never stops by itself |
| `list_platform_reports()`, `moderate_content(p_kind, p_id, p_op, p_reason)` | `hide` (post, comment) or `dismiss` |
| `list_platform_targets(p_kind, p_query, p_limit, p_offset)` | `community`, `room`, `tournament` |
| `set_community_lock(p_id, p_locked, p_reason)` | |
| `close_room_as_platform(p_id, p_reason)` | A running game is cancelled without a result. Tournament rooms are refused |
| `cancel_tournament_as_platform(p_id, p_confirm_name, p_reason)` | Cannot be undone |
| `reassign_lead(p_kind, p_id, p_expected, p_user, p_reason)` | New lead must hold Admin and not be restricted; one community per owner |
| `list_announcements()`, `save_announcement(p_id, p_expected_version, p_value)`, `stop_announcement(p_id)` | Version 0 creates. The client picks the id, so a retry does not post twice |
| `list_admin_audit(p_query, p_area, p_limit, p_offset)` | Area `all`, `acc`, `mod`, `ann`, `cat`, `ui`, `set` |

## RPCs for players

| RPC | Granted to |
|---|---|
| `read_app_config()`, `read_app_asset(p_id)`, `read_app_inbox()`, `read_community_lock(p_id)` | anon, authenticated |
| `accept_role_invite(p_token)`, `report_content(p_kind, p_id, p_reason)`, `mark_inbox_read(p_announcements, p_notifications)` | authenticated |

`read_app_inbox()` returns only what this caller may see. The invited email must match and be verified.

## Configuration values

- `settings`: switches `reg quick room comm cup se de gk obs`; `open` 1–20 (5), `early` 5–60 minutes (15), `uid` 7–90 days (30), `post` 200–2000 characters (2000). `quick` is a page switch on the web only, Quick Team has no server side.
- `catalog`: 32 rank scores (0.5–100, step 0.5, never falling), Tier 1–5 (never rising), hidden heroes `off`, added heroes `add`; at least 10 heroes stay visible. `series_hero_base` keeps the original list, `series_hero_catalog` = base + `add` − `off`.
- `ui`: preset, accent (contrast at least 4.5:1), logo, home texts and blocks, artwork per page, footer, event dates.
- `gamedata`: up to 500 entries each for items, runes, badges, spells. Stored only; no page shows it yet.

## Error codes

The exception message is the code; the web maps it in `src/api/platformAdmin.ts` and `src/platform/errors.ts`. `invalid_config` carries a detail. GoTrue hides `registration_closed` behind "Database error saving new user", so the web hides sign-up while `reg` is off.

## Operations

1. TOTP must be on in Supabase Auth. Without it nobody can reach `aal2` and the admin area stays closed.
2. The web and the database can ship in either order: without these RPCs the web runs on built-in defaults.
3. Each Super Admin should set up TOTP right after release. Until then, someone holding only the password could enrol their own device.

A lost phone: remove the factor in the Supabase dashboard, then set it up again. An invite to someone without an account is unusable while `reg` is off.

## Known limits

- `create_tournament` does not check the platform role; the Owner postponed this.
- A hidden comment cannot be restored. A hidden post can be shown again only by Super Admin.
