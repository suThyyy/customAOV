# Supabase migrations ledger (manual/applied records)

Ghi nhận migration đã apply để tránh replay. Không sửa file SQL đã apply.

## Applied

- `20261222_01_game_match_history_v1.sql`
  - Project: `mbgiwrocfacxianindfp` (ap-northeast-1)
  - Applied: 2026-12-22 via Supabase MCP `apply_migration` name=`game_match_history_v1`
  - Migration history version: `20261222021443`
  - Note: DO NOT REPLAY

- `20261224_01_game_match_history_case2.sql`
  - Project: `mbgiwrocfacxianindfp` (ap-northeast-1)
  - Migration history version: `20261225012438`
  - Note: DO NOT REPLAY

- `20261225_02_match_history_read_rpcs.sql`
  - Project: `mbgiwrocfacxianindfp` (ap-northeast-1)
  - Applied via Supabase MCP `apply_migration` name=`20261225_02_match_history_read_rpcs`
  - Migration history version: `20261226020709`
  - Note: SQL file bytes/header left unchanged (still contains "CHUA APPLY"); DO NOT REPLAY / DO NOT edit applied SQL

- `20261225_01_game_profiles_privacy.sql`
  - Project: `mbgiwrocfacxianindfp` (ap-northeast-1)
  - Applied: 2026-12-26 via Supabase MCP `apply_migration` name=`20261225_01_game_profiles_privacy` (Owner approved)
  - Migration history version: `20261226035141`
  - Rollback-test: `db/verification/huy68_game_profiles_privacy_rollback_test.sql` PASS (transaction-only, ROLLBACK) before apply
  - Verify: anon/authenticated SELECT game_uid/world_id/uid_changed_at/uid_change_available_at = false; safe columns (ingame_name/current_rank etc.) = true
  - Note: SQL file bytes/header left unchanged (still contains "CHUA APPLY" comment); DO NOT REPLAY / DO NOT edit applied SQL
