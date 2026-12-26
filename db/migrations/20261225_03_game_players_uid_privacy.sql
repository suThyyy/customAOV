-- HUY-68 Step 3: khóa lộ UID qua game_players + roster/detail reads (CHƯA APPLY — chờ Owner duyệt).
-- Mục tiêu:
--   * authenticated không đọc trực tiếp game_players.game_uid/world_id.
--   * read_game_roster/competition_detail_roster/read_game_detail_v2 không trả UID/world_id.
--   * Giữ field FE đang dùng: game_id, member_id, display_name, slot, team, skill_mode, skill_value, skill_score + metadata roster.
-- Không sửa dữ liệu. Không đổi RLS policy. Không đổi quyền service_role/postgres.
-- Chạy sau 20261225_02_match_history_read_rpcs.sql.
-- Rollback-test: db/verification/huy68_game_players_uid_privacy_rollback_test.sql

begin;

-- 1) game_players: khóa đọc trực tiếp cột nhạy cảm (giống pattern Step 1).
revoke all on public.game_players from public, anon, authenticated;

grant select (
  game_id,
  member_id,
  display_name,
  slot,
  team,
  skill_mode,
  skill_value,
  skill_score
) on public.game_players to authenticated;

-- 2) read_game_roster: trả payload không chứa game_uid/world_id.
create or replace function public.read_game_roster(p_game_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare h public.game_roster_snapshots;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 select * into h from public.game_roster_snapshots where game_id=p_game_id and sealed
  and public.huy9_can_access_room(room_id);
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 return jsonb_build_object('game_id',h.game_id,'room_id',h.room_id,'snapshot_origin',h.snapshot_origin,
  'source_version',h.source_version,'captured_at',h.captured_at,
  'players',(select jsonb_agg(jsonb_build_object(
    'game_id', p.game_id,
    'member_id', p.member_id,
    'display_name', p.display_name,
    'slot', p.slot,
    'team', p.team,
    'skill_mode', p.skill_mode,
    'skill_value', p.skill_value,
    'skill_score', p.skill_score
  ) order by p.slot) from public.game_players p where game_id=h.game_id));
end $function$;

notify pgrst, 'reload schema';

commit;
