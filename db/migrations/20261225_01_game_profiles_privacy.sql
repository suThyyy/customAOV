-- HUY-68 Step 1: thu hẹp quyền đọc public.game_profiles (CHƯA APPLY — chờ Owner duyệt).
-- Mục tiêu: anon/authenticated không đọc được game_uid, world_id và mốc đổi UID của người khác;
-- vẫn giữ id/user_id/ingame_name/current_tier/current_rank/main_roles/system_mmr/created_at
-- để community/room hiển thị tên ingame, rank, đường như hiện tại.
-- Không đổi dữ liệu, cột, RLS policy, trigger hay quyền của service_role/postgres.
-- Sau migration này, mọi đường đọc UID của chính mình phải đi qua RPC có ACL (Step 2).
-- Rollback-test: db/verification/huy68_game_profiles_privacy_rollback_test.sql

begin;

revoke all on public.game_profiles from public, anon, authenticated;

grant select (
  id,
  user_id,
  ingame_name,
  current_tier,
  current_rank,
  main_roles,
  system_mmr,
  created_at
) on public.game_profiles to anon, authenticated;

commit;
