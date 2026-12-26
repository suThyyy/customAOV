-- HUY-68 Step 2 rollback-test cho 20261225_01 + 20261225_02
-- TRANSACTION ONLY: BEGIN; ... ROLLBACK; KHÔNG COMMIT.
-- Bao gồm thân migration 01+02 (commit đã bỏ) để kiểm chứng trước khi apply.
-- Chạy trên project đích với quyền postgres; mọi thay đổi bị hoàn tác.

-- === APPLY MIGRATION 01 (transaction) ===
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
-- commit stripped (rollback test)
-- === APPLY MIGRATION 02 (transaction) ===
-- HUY-68/69/70/71 Step 2: RPC đọc có ACL + luồng link/đổi/gỡ UID thống nhất (CHƯA APPLY — chờ Owner duyệt).
-- Phương án A: SECURITY DEFINER + search_path cố định + chặn anonymous + tự kiểm auth.uid()/quyền phòng-giải.
-- Nguyên tắc dữ liệu:
--   * Chỉ xem thống kê/lịch sử của chính mình; mọi p_user khác auth.uid() bị từ chối 42501.
--   * Không trả game_uid/world_id của người khác; read_match_detail trả null cho uid/worldId của mọi player.
--   * Người có quyền vào phòng/giải (Host, thành viên active, BTC giải) được xem chi tiết ván.
--   * Link/đổi/gỡ UID một luồng, mốc chờ 15 ngày (uid_change_available_at), gỡ link giữ mốc.
-- Chạy sau 20261225_01_game_profiles_privacy.sql. Không sửa migration đã apply.
-- Rollback-test: db/verification/huy68_read_rpcs_rollback_test.sql

begin;

-- ---------------------------------------------------------------------------
-- 1) Helper riêng (không grant EXECUTE cho role client)
-- ---------------------------------------------------------------------------
create or replace function public.match_history_require_account()
returns uuid
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
begin
  if auth.uid() is null
     or coalesce(auth.role(), '') <> 'authenticated'
     or public.huy9_is_anonymous_session() then
    raise exception 'authenticated account required' using errcode = '42501';
  end if;
  return auth.uid();
end $$;

create or replace function public.match_history_can_read_room(p_room_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select public.match_history_require_account() is not null
    and (
      public.can_read_game_roster(p_room_id)
      or exists (
        select 1
        from public.rooms r
        join public.competition_tournaments t on t.id = r.competition_tournament_id
        where r.id = p_room_id
          and t.btc_id = public.match_history_require_account()
      )
    )
$$;

-- Tập ván đã lọc cho thống kê/lịch sử cá nhân; dùng lại bộ lọc của profile_stats.
create or replace function public.match_history_filtered_rows(
  p_user uuid,
  p_modes text[] default null,
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_hero int default null,
  p_lane int default null,
  p_last int default null,
  p_community uuid default null,
  p_team uuid default null,
  p_tournament uuid default null,
  p_bo int default null,
  p_color text default null,
  p_won boolean default null,
  p_mvp boolean default null
)
returns setof public.v_player_games
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select v.*
  from public.v_player_games v
  where v.user_id = p_user
    and (p_modes is null or v.mode = any(p_modes))
    and (p_from is null or v.started_at >= p_from)
    and (p_to is null or v.started_at < p_to)
    and (p_hero is null or v.hero_id = p_hero)
    and (p_lane is null or v.lane = p_lane)
    and (p_community is null or v.community_id = p_community)
    and (p_team is null or v.team_id = p_team)
    and (p_tournament is null or v.tournament_id = p_tournament)
    and (p_bo is null or v.best_of = p_bo)
    and (p_color is null or v.color = p_color)
    and (p_won is null or v.won = p_won)
    and (p_mvp is null or v.is_mvp = p_mvp)
  order by v.started_at desc, v.game_no desc
  limit p_last
$$;

-- ---------------------------------------------------------------------------
-- 2) Link/đổi/gỡ UID thống nhất (15 ngày)
-- ---------------------------------------------------------------------------
create or replace function public.read_my_game_link()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  g public.game_profiles%rowtype;
begin
  select * into g from public.game_profiles where user_id = v_uid;
  return jsonb_build_object(
    'uid', g.game_uid,
    'worldId', g.world_id,
    'ingameName', nullif(btrim(g.ingame_name), ''),
    'linkedAt', g.uid_changed_at,
    'changeAvailableAt', g.uid_change_available_at,
    'canChangeUid', g.uid_change_available_at is null
      or statement_timestamp() >= g.uid_change_available_at,
    'verified', false
  );
end $$;

create or replace function public.set_my_game_link(
  p_world int,
  p_uid text,
  p_ingame_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  v_norm_uid text := nullif(btrim(p_uid), '');
  v_name text := nullif(btrim(coalesce(p_ingame_name, '')), '');
  g public.game_profiles%rowtype;
begin
  if p_world is null or p_world <= 0 then
    raise exception 'worldId khong hop le' using errcode = '22023';
  end if;
  if v_norm_uid is null or v_norm_uid !~ '^[0-9]+$' then
    raise exception 'UID khong hop le' using errcode = '22023';
  end if;
  if v_name is not null and length(v_name) > 40 then
    raise exception 'ingameName khong hop le' using errcode = '22023';
  end if;

  insert into public.game_profiles (user_id, ingame_name)
  values (v_uid, coalesce(v_name, v_norm_uid))
  on conflict (user_id) do nothing;

  select * into g from public.game_profiles where user_id = v_uid for update;

  -- Cùng UID + world: chỉ cập nhật tên, không tiêu mốc 15 ngày.
  if g.game_uid = v_norm_uid and g.world_id = p_world then
    if v_name is not null and v_name is distinct from g.ingame_name then
      update public.game_profiles set ingame_name = v_name where id = g.id;
    end if;
    return public.read_my_game_link();
  end if;

  if g.uid_change_available_at is not null
     and statement_timestamp() < g.uid_change_available_at then
    raise exception 'Duoc doi UID sau %', g.uid_change_available_at using errcode = '23514';
  end if;

  if exists (
    select 1 from public.game_profiles
    where game_uid = v_norm_uid and world_id = p_world and user_id <> v_uid
  ) then
    raise exception 'UID da thuoc nguoi khac' using errcode = '23505';
  end if;

  update public.game_profiles
  set game_uid = v_norm_uid,
      world_id = p_world,
      ingame_name = coalesce(v_name, nullif(btrim(ingame_name), ''), v_norm_uid),
      uid_changed_at = statement_timestamp(),
      uid_change_available_at = statement_timestamp() + interval '15 days'
  where id = g.id;

  return public.read_my_game_link();
end $$;

create or replace function public.clear_my_game_link()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
begin
  -- Gỡ liên kết nhưng GIỮ uid_changed_at / uid_change_available_at (mốc 15 ngày).
  update public.game_profiles
  set game_uid = null,
      world_id = null
  where user_id = v_uid;
  return public.read_my_game_link();
end $$;

-- ---------------------------------------------------------------------------
-- 3) Lịch sử cá nhân / phòng (không trả UID người khác)
-- ---------------------------------------------------------------------------
create or replace function public.read_match_history(
  p_page int default 1,
  p_page_size int default 10,
  p_modes text[] default null,
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_last int default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  v_page int := greatest(1, coalesce(p_page, 1));
  v_size int := greatest(1, least(coalesce(p_page_size, 10), 50));
  v_rows jsonb;
  v_total int;
begin
  select count(*) into v_total
  from public.match_history_filtered_rows(
    v_uid, p_modes, p_from, p_to, null, null, p_last, null, null, null, null, null, null, null
  );

  select coalesce(jsonb_agg(jsonb_build_object(
    'gameId', v.game_id,
    'seriesId', v.series_id,
    'gameNo', v.game_no,
    'bestOf', v.best_of,
    'mode', v.mode,
    'startedAt', v.started_at,
    'confirmedAt', sg.confirmed_at,
    'hostWinner', v.winner,
    'syncStatus', v.sync_status,
    'uidHits', c.uid_hits,
    'resultConflict', v.result_conflict,
    'roomId', v.room_id,
    'roomName', r.room_name,
    'communityId', v.community_id,
    'tournamentId', v.tournament_id,
    'teamId', v.team_id,
    'canViewDetail', public.match_history_can_read_room(v.room_id),
    'heroId', v.hero_id,
    'lane', v.lane,
    'kill', v.kill,
    'death', v.death,
    'assist', v.assist,
    'mvp', v.mvp,
    'mvpScore', v.mvp_score,
    'won', v.won
  ) order by v.started_at desc, v.game_no desc), '[]'::jsonb)
  into v_rows
  from (
    select * from public.match_history_filtered_rows(
      v_uid, p_modes, p_from, p_to, null, null, p_last, null, null, null, null, null, null, null
    )
    offset (v_page - 1) * v_size
    limit v_size
  ) v
  left join public.series_games sg on sg.id = v.game_id
  left join public.game_context c on c.game_id = v.game_id
  left join public.rooms r on r.id = v.room_id;

  return jsonb_build_object('items', v_rows, 'total', v_total, 'page', v_page, 'pageSize', v_size);
end $$;

create or replace function public.read_room_match_history(
  p_room_id uuid,
  p_page int default 1,
  p_page_size int default 20
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  v_page int := greatest(1, coalesce(p_page, 1));
  v_size int := greatest(1, least(coalesce(p_page_size, 20), 50));
  v_rows jsonb;
begin
  if not public.match_history_can_read_room(p_room_id) then
    raise exception 'Room access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'gameId', v.game_id,
    'seriesId', v.series_id,
    'gameNo', v.game_no,
    'bestOf', v.best_of,
    'mode', v.mode,
    'startedAt', v.started_at,
    'confirmedAt', sg.confirmed_at,
    'hostWinner', v.winner,
    'syncStatus', v.sync_status,
    'uidHits', c.uid_hits,
    'resultConflict', v.result_conflict,
    'roomId', v.room_id,
    'roomName', r.room_name,
    'communityId', v.community_id,
    'tournamentId', v.tournament_id,
    'teamId', v.team_id,
    'canViewDetail', true,
    'userId', v.user_id,
    'displayName', coalesce(
      nullif(btrim(p.display_name), ''),
      nullif(btrim(gp.ingame_name), ''),
      'Người chơi'
    ),
    'team', v.team,
    'heroId', v.hero_id,
    'lane', v.lane,
    'kill', v.kill,
    'death', v.death,
    'assist', v.assist,
    'mvp', v.mvp,
    'mvpScore', v.mvp_score,
    'won', v.won
  ) order by v.started_at desc, v.game_no desc, v.team, v.user_id), '[]'::jsonb)
  into v_rows
  from (
    select * from public.v_player_games
    where room_id = p_room_id
    offset (v_page - 1) * v_size
    limit v_size
  ) v
  left join public.series_games sg on sg.id = v.game_id
  left join public.game_context c on c.game_id = v.game_id
  left join public.rooms r on r.id = v.room_id
  left join public.profiles p on p.id = v.user_id
  left join public.game_profiles gp on gp.user_id = v.user_id;

  return jsonb_build_object('roomId', p_room_id, 'items', v_rows, 'page', v_page, 'pageSize', v_size);
end $$;

-- ---------------------------------------------------------------------------
-- 4) Chi tiết ván: quyền phòng/giải, KHÔNG trả UID người khác
-- ---------------------------------------------------------------------------
create or replace function public.read_match_detail(p_game_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  c public.game_context%rowtype;
  g public.series_games%rowtype;
  l public.game_match_links%rowtype;
  m public.game_matches%rowtype;
  v_result_conflict boolean := false;
begin
  select * into c from public.game_context where game_id = p_game_id;
  if not found then
    raise exception 'Game access denied' using errcode = '42501';
  end if;
  if not public.match_history_can_read_room(c.room_id) then
    raise exception 'Game access denied' using errcode = '42501';
  end if;
  select * into g from public.series_games where id = p_game_id;
  if not found then
    raise exception 'Game access denied' using errcode = '42501';
  end if;

  select * into l from public.game_match_links where game_id = p_game_id;
  if found then
    select * into m from public.game_matches where match_id = l.match_id;
    if found and m.win_camp is not null and g.winner is not null then
      v_result_conflict := g.winner <> case m.win_camp
        when 1 then l.blue_team
        else case l.blue_team when 'a' then 'b' else 'a' end
      end;
    end if;
  end if;

  return jsonb_build_object(
    'gameId', p_game_id,
    'context', jsonb_build_object(
      'roomId', c.room_id,
      'seriesId', c.series_id,
      'gameNo', g.game_no,
      'bestOf', c.best_of,
      'mode', c.mode,
      'communityId', c.community_id,
      'tournamentId', c.tournament_id,
      'nodeId', c.node_id,
      'teamAId', c.team_a_id,
      'teamBId', c.team_b_id,
      'startedAt', g.started_at,
      'confirmedAt', g.confirmed_at,
      'hostWinner', g.winner
    ),
    'provider', case when l.match_id is null then null else jsonb_build_object(
      'matchId', m.match_id,
      'worldId', m.world_id,
      'deskId', m.desk_id,
      'deskSeq', m.desk_seq,
      'gameType', m.game_type,
      'gameTypeName', m.game_type_name,
      'mapId', m.map_id,
      'mapType', m.map_type,
      'startTime', m.start_time,
      'durationSec', m.duration_sec,
      'winCamp', m.win_camp,
      'playerCount', m.player_count,
      'isBotMatch', m.is_bot_match,
      'isAiMode', m.is_ai_mode,
      'isWarmBattle', m.is_warm_battle
    ) end,
    'resultConflict', v_result_conflict,
    'players', coalesce((
      select jsonb_agg(jsonb_build_object(
        -- Không trả game_uid / world_id của bất kỳ người chơi nào.
        'uid', null,
        'worldId', null,
        'displayName', coalesce(
          nullif(btrim(gp.display_name), ''),
          nullif(btrim(pr.display_name), ''),
          nullif(btrim(gpr.ingame_name), ''),
          nullif(btrim(d.name), ''),
          'Người chơi'
        ),
        'side', gp.team,
        'color', case when d.camp = 1 then 'blue' when d.camp = 2 then 'red' else null end,
        'linkedUserId', rm.user_id,
        'heroId', coalesce(d.hero_id, dh.game_hero_id),
        'heroName', coalesce(d.hero_name, dh.hero_name),
        'skinId', d.skin_id,
        'heroLevel', d.hero_level,
        'playerLevel', d.player_level,
        'lane', d.lane,
        'laneName', dl.name,
        'assignedLane', null,
        'mainRole', gpr.main_roles[1],
        'kill', d.kill,
        'death', d.death,
        'assist', d.assist,
        'gold', d.gold,
        'damageToHero', d.damage_to_hero,
        'damageTakenFromHero', d.damage_taken_from_hero,
        'damageToTurret', d.damage_to_turret,
        'mvp', d.mvp,
        'isMvp', d.is_mvp,
        'mvpScore', d.mvp_score,
        'mvpScoreRaw', d.mvp_score_raw,
        'badges', coalesce(d.badges, '{}'::text[]),
        'equips', coalesce((
          select jsonb_agg(jsonb_build_object(
            'itemId', e.item_id, 'count', e.count, 'name', di.item_name
          ) order by e.slot)
          from public.game_match_equips e
          left join public.dim_items di on di.game_item_id = e.item_id
          where e.match_id = d.match_id and e.uid = d.uid
        ), '[]'::jsonb),
        'rongyuFlag', d.rongyu_flag,
        'matched', d.match_id is not null and gp.team = case d.camp
          when 1 then l.blue_team
          else case l.blue_team when 'a' then 'b' else 'a' end
        end
      ) order by gp.slot)
      from public.game_players gp
      left join public.room_members rm on rm.id = gp.member_id
      left join public.profiles pr on pr.id = rm.user_id
      left join public.game_profiles gpr on gpr.user_id = rm.user_id
      left join public.game_match_players d
        on d.match_id = l.match_id
       and d.uid = gp.game_uid
       and d.world_id is not distinct from gp.world_id
      left join public.dim_lanes dl on dl.id = d.lane
      left join public.dim_heroes dh on dh.game_hero_id = d.hero_id
      where gp.game_id = p_game_id
    ), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------------------
-- 5) Thống kê cá nhân (mặc định chính mình; p_user khác bị từ chối)
-- ---------------------------------------------------------------------------
create or replace function public.read_profile_statistics(
  p_user uuid default null,
  p_modes text[] default null,
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_hero int default null,
  p_lane int default null,
  p_last int default null,
  p_community uuid default null,
  p_team uuid default null,
  p_tournament uuid default null,
  p_bo int default null,
  p_color text default null,
  p_won boolean default null,
  p_mvp boolean default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_uid uuid := public.match_history_require_account();
  v_base jsonb;
begin
  if coalesce(p_user, v_uid) <> v_uid then
    raise exception 'Statistics are private to their owner' using errcode = '42501';
  end if;

  v_base := public.profile_stats(
    v_uid, p_modes, p_from, p_to, p_hero, p_lane, p_last,
    p_community, p_team, p_tournament, p_bo, p_color, p_won, p_mvp
  );

  return v_base || jsonb_build_object(
    'gameCount', v_base->'games',
    'gamesWithStats', v_base->'games_with_stats',
    'recordRate', v_base->'record_rate',
    'winRate', v_base->'win_rate',
    'resultCount', v_base->'results',
    'byMode', coalesce((
      select jsonb_agg(jsonb_build_object('mode', x.mode, 'gameCount', x.n, 'winRate', x.wr) order by x.mode)
      from (
        select v.mode, count(*) n,
          round(100.0 * count(*) filter (where v.won and not v.result_conflict)
            / nullif(count(*) filter (where not v.result_conflict), 0), 1) wr
        from public.match_history_filtered_rows(
          v_uid, p_modes, p_from, p_to, p_hero, p_lane, p_last,
          p_community, p_team, p_tournament, p_bo, p_color, p_won, p_mvp
        ) v
        group by v.mode
      ) x
    ), '[]'::jsonb),
    'byLane', coalesce((
      select jsonb_agg(jsonb_build_object('lane', x.lane, 'gameCount', x.n, 'winRate', x.wr) order by x.lane)
      from (
        select v.lane, count(*) n,
          round(100.0 * count(*) filter (where v.won and not v.result_conflict)
            / nullif(count(*) filter (where not v.result_conflict), 0), 1) wr
        from public.match_history_filtered_rows(
          v_uid, p_modes, p_from, p_to, p_hero, p_lane, p_last,
          p_community, p_team, p_tournament, p_bo, p_color, p_won, p_mvp
        ) v
        group by v.lane
      ) x
    ), '[]'::jsonb),
    'byHero', coalesce((
      select jsonb_agg(jsonb_build_object(
        'heroId', x.hero_id, 'heroName', dh.hero_name, 'lane', x.lane, 'gameCount', x.n,
        'winRate', x.wr, 'avgScore', x.avg_score
      ) order by x.n desc, x.hero_id nulls last)
      from (
        select v.hero_id, v.lane, count(*) n,
          round(100.0 * count(*) filter (where v.won and not v.result_conflict)
            / nullif(count(*) filter (where not v.result_conflict), 0), 1) wr,
          round(avg(v.mvp_score), 2) avg_score
        from public.match_history_filtered_rows(
          v_uid, p_modes, p_from, p_to, p_hero, p_lane, p_last,
          p_community, p_team, p_tournament, p_bo, p_color, p_won, p_mvp
        ) v
        group by v.hero_id, v.lane
      ) x
      left join public.dim_heroes dh on dh.game_hero_id = x.hero_id
    ), '[]'::jsonb),
    'byTournament', coalesce((
      select jsonb_agg(jsonb_build_object('tournamentId', x.tournament_id, 'gameCount', x.n, 'winRate', x.wr)
        order by x.n desc, x.tournament_id nulls last)
      from (
        select v.tournament_id, count(*) n,
          round(100.0 * count(*) filter (where v.won and not v.result_conflict)
            / nullif(count(*) filter (where not v.result_conflict), 0), 1) wr
        from public.match_history_filtered_rows(
          v_uid, p_modes, p_from, p_to, p_hero, p_lane, p_last,
          p_community, p_team, p_tournament, p_bo, p_color, p_won, p_mvp
        ) v
        group by v.tournament_id
      ) x
    ), '[]'::jsonb),
    'form', jsonb_build_object(
      'previous', '{}'::jsonb,
      'recent', '{}'::jsonb,
      'currentStreak', 0,
      'longestStreak', 0,
      'trend', '[]'::jsonb
    ),
    'teammates', '[]'::jsonb,
    'opponents', '[]'::jsonb,
    'records', '[]'::jsonb
  );
end $$;

-- ---------------------------------------------------------------------------
-- 6) ACL: chỉ authenticated; anon/public/service_role không gọi trực tiếp
-- ---------------------------------------------------------------------------
do $$
declare
  sig text;
begin
  foreach sig in array array[
    'match_history_require_account()',
    'match_history_can_read_room(uuid)',
    'match_history_filtered_rows(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)',
    'read_my_game_link()',
    'set_my_game_link(int,text,text)',
    'clear_my_game_link()',
    'read_match_history(int,int,text[],timestamptz,timestamptz,int)',
    'read_room_match_history(uuid,int,int)',
    'read_match_detail(uuid)',
    'read_profile_statistics(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)'
  ]
  loop
    execute format('revoke all on function public.%s from public, anon, authenticated, service_role', sig);
  end loop;

  foreach sig in array array[
    'read_my_game_link()',
    'set_my_game_link(int,text,text)',
    'clear_my_game_link()',
    'read_match_history(int,int,text[],timestamptz,timestamptz,int)',
    'read_room_match_history(uuid,int,int)',
    'read_match_detail(uuid)',
    'read_profile_statistics(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)'
  ]
  loop
    execute format('grant execute on function public.%s to authenticated', sig);
  end loop;
end $$;

notify pgrst, 'reload schema';
-- commit stripped (rollback test)
-- === ROLLBACK TEST ===
create temp table huy68_rpc_results(step text, ok boolean, detail jsonb) on commit drop;

create or replace function pg_temp.expect_42501(p_sql text)
returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when insufficient_privilege then
  return true;
when others then
  if sqlstate = '42501' then return true; end if;
  return false;
end $$;

create or replace function pg_temp.expect_error(p_sql text, p_sqlstate text default null)
returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when others then
  if p_sqlstate is null then return true; end if;
  return sqlstate = p_sqlstate;
end $$;

create or replace function pg_temp.set_auth(p_role text, p_uid uuid default null, p_is_anon boolean default false)
returns void language plpgsql as $$
begin
  perform set_config('role', p_role, true);
  if p_uid is null then
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', p_role, true);
    perform set_config('request.jwt.claims', jsonb_build_object('role', p_role)::text, true);
  else
    perform set_config('request.jwt.claim.sub', p_uid::text, true);
    perform set_config('request.jwt.claim.role', p_role, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', p_uid, 'role', p_role, 'is_anonymous', p_is_anon)::text, true);
  end if;
end $$;

create or replace function pg_temp.reset_auth()
returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

do $$
declare
  v_public text[] := array[
    'read_my_game_link()',
    'set_my_game_link(int,text,text)',
    'clear_my_game_link()',
    'read_match_history(int,int,text[],timestamptz,timestamptz,int)',
    'read_room_match_history(uuid,int,int)',
    'read_match_detail(uuid)',
    'read_profile_statistics(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)'
  ];
  v_helpers text[] := array[
    'match_history_require_account()',
    'match_history_can_read_room(uuid)',
    'match_history_filtered_rows(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)'
  ];
  sig text;
  v_all_prosecdef boolean := true;
  v_all_search_path boolean := true;
  v_anon_blocked boolean := true;
  v_auth_granted boolean := true;
  v_helpers_locked boolean := true;
  v_member_user uuid := '708b6a82-ef38-4321-b925-d38afced35f8';
  v_room_id uuid := 'bdf719a9-cb5e-4920-b547-b06d2735791f';
  v_game_id uuid := 'e94ae823-ddaa-48ce-9a6e-8e0614fce266';
  v_outsider uuid := '5eed0000-0000-4000-8000-000000000001';
  v_other uuid := 'c9e3bc61-37cd-46b9-8d5a-826714926204';
  v_link_user uuid;
  v_link_user2 uuid;
  v_detail jsonb;
  v_stats jsonb;
  v_link jsonb;
  v_link2 jsonb;
  v_uid_visible boolean;
  b1 boolean; b2 boolean; b3 boolean; b4 boolean; b5 boolean;
begin
  -- A) function metadata: SECURITY DEFINER + fixed search_path
  foreach sig in array v_public || v_helpers loop
    v_all_prosecdef := v_all_prosecdef and exists (
      select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname='public' and p.oid = to_regprocedure('public.'||sig) and p.prosecdef
    );
    v_all_search_path := v_all_search_path and exists (
      select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname='public' and p.oid = to_regprocedure('public.'||sig)
        and p.proconfig is not null
        and exists (select 1 from unnest(p.proconfig) c where c = 'search_path=pg_catalog, public')
    );
  end loop;
  insert into huy68_rpc_results values
    ('rpc_security_definer', v_all_prosecdef, jsonb_build_object('count', cardinality(v_public||v_helpers))),
    ('rpc_search_path_fixed', v_all_search_path, jsonb_build_object('count', cardinality(v_public||v_helpers)));

  -- B) ACL
  foreach sig in array v_public loop
    v_anon_blocked := v_anon_blocked and not has_function_privilege('anon', 'public.'||sig, 'EXECUTE');
    v_auth_granted := v_auth_granted and has_function_privilege('authenticated', 'public.'||sig, 'EXECUTE');
  end loop;
  foreach sig in array v_helpers loop
    v_helpers_locked := v_helpers_locked
      and not has_function_privilege('anon', 'public.'||sig, 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.'||sig, 'EXECUTE');
  end loop;
  insert into huy68_rpc_results values
    ('anon_cannot_execute_public_rpcs', v_anon_blocked, '{}'::jsonb),
    ('authenticated_can_execute_public_rpcs', v_auth_granted, '{}'::jsonb),
    ('helper_functions_not_granted_to_clients', v_helpers_locked, '{}'::jsonb);

  -- C) anon runtime rejected
  perform pg_temp.set_auth('anon', null, false);
  b1 := pg_temp.expect_42501('select public.read_my_game_link()');
  b2 := pg_temp.expect_42501('select public.read_match_history()');
  b3 := pg_temp.expect_42501($q$select public.read_match_detail('e94ae823-ddaa-48ce-9a6e-8e0614fce266'::uuid)$q$);
  b4 := pg_temp.expect_42501('select public.read_profile_statistics()');
  b5 := pg_temp.expect_42501($q$select public.set_my_game_link(1011,'999','x')$q$);
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values
    ('anon_runtime_read_my_game_link_rejected', b1, '{}'::jsonb),
    ('anon_runtime_read_match_history_rejected', b2, '{}'::jsonb),
    ('anon_runtime_read_match_detail_rejected', b3, '{}'::jsonb),
    ('anon_runtime_read_profile_statistics_rejected', b4, '{}'::jsonb),
    ('anon_runtime_set_link_rejected', b5, '{}'::jsonb);

  -- D) anonymous authenticated session rejected
  perform pg_temp.set_auth('authenticated', v_member_user, true);
  b1 := pg_temp.expect_42501('select public.read_my_game_link()');
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values ('anonymous_session_rejected', b1, '{}'::jsonb);

  -- E) outsider cannot read room history/detail
  perform pg_temp.set_auth('authenticated', v_outsider, false);
  b1 := pg_temp.expect_42501($q$select public.read_room_match_history('bdf719a9-cb5e-4920-b547-b06d2735791f'::uuid)$q$);
  b2 := pg_temp.expect_42501($q$select public.read_match_detail('e94ae823-ddaa-48ce-9a6e-8e0614fce266'::uuid)$q$);
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values
    ('outsider_room_history_rejected', b1, '{}'::jsonb),
    ('outsider_match_detail_rejected', b2, '{}'::jsonb);

  -- F) member can read own data; detail hides uid/worldId; other stats rejected
  perform pg_temp.set_auth('authenticated', v_member_user, false);
  v_link := public.read_my_game_link();
  v_stats := public.read_profile_statistics();
  v_detail := public.read_match_detail(v_game_id);
  select bool_and((p->>'uid') is null and (p->>'worldId') is null)
    into v_uid_visible
  from jsonb_array_elements(coalesce(v_detail->'players','[]'::jsonb)) p;
  b1 := pg_temp.expect_42501(format('select public.read_profile_statistics(%L::uuid)', v_other));
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values
    ('member_read_my_game_link_ok', v_link is not null and v_link ?& array['uid','worldId','ingameName','linkedAt','changeAvailableAt','canChangeUid','verified'], '{}'::jsonb),
    ('member_read_profile_statistics_self_only_shape', v_stats ? 'games' and v_stats ? 'win_rate' and v_stats ? 'byMode' and v_stats ? 'byHero' and v_stats ? 'gameCount', '{}'::jsonb),
    ('member_read_match_detail_ok', v_detail->>'gameId' = v_game_id::text and jsonb_typeof(v_detail->'players') = 'array', jsonb_build_object('playerCount', jsonb_array_length(coalesce(v_detail->'players','[]'::jsonb)))),
    ('match_detail_hides_uid_worldid_for_all_players', coalesce(v_uid_visible, true), jsonb_build_object('playerCount', jsonb_array_length(coalesce(v_detail->'players','[]'::jsonb)))),
    ('other_user_stats_rejected', b1, '{}'::jsonb);

  -- G) link/change/unlink flow (15 days) on temp auth users
  perform pg_temp.reset_auth();
  v_link_user := gen_random_uuid();
  v_link_user2 := gen_random_uuid();
  insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    (v_link_user, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'huy68-link1@test.local', '', now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
    (v_link_user2, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'huy68-link2@test.local', '', now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now())
  on conflict (id) do nothing;
  insert into public.profiles (id, display_name) values (v_link_user,'HUY68 Link 1'),(v_link_user2,'HUY68 Link 2') on conflict (id) do nothing;
  insert into public.game_profiles (user_id, ingame_name) values (v_link_user,'HUY68 Link 1'),(v_link_user2,'HUY68 Link 2') on conflict (user_id) do nothing;

  perform pg_temp.set_auth('authenticated', v_link_user, false);
  v_link := public.set_my_game_link(1011, '999001122', 'Tester One');
  b1 := (v_link->>'uid') = '999001122' and (v_link->>'worldId')::int = 1011 and (v_link->>'changeAvailableAt') is not null and (v_link->>'canChangeUid') = 'false';
  v_link2 := public.set_my_game_link(1011, '999001122', 'Tester Renamed');
  b2 := (v_link2->>'uid') = '999001122' and (v_link2->>'ingameName') = 'Tester Renamed' and (v_link2->>'changeAvailableAt') = (v_link->>'changeAvailableAt');
  b3 := pg_temp.expect_error($q$select public.set_my_game_link(1011,'999001123','x')$q$, '23514');
  v_link2 := public.clear_my_game_link();
  b4 := (v_link2->>'uid') is null and (v_link2->>'worldId') is null and (v_link2->>'changeAvailableAt') = (v_link->>'changeAvailableAt') and (v_link2->>'canChangeUid') = 'false';
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values
    ('link_sets_uid_and_15_day_window', b1, jsonb_build_object('changeAvailableAt', v_link->>'changeAvailableAt')),
    ('same_uid_keeps_cooldown_and_updates_name', b2, '{}'::jsonb),
    ('change_uid_before_cooldown_rejected', b3, '{}'::jsonb),
    ('clear_keeps_cooldown_marker', b4, '{}'::jsonb);

  -- cleared UID can be claimed by other user
  perform pg_temp.set_auth('authenticated', v_link_user2, false);
  v_link2 := public.set_my_game_link(1011, '999001122', 'Other');
  b1 := (v_link2->>'uid') = '999001122';
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values ('cleared_uid_can_be_claimed_by_other', b1, '{}'::jsonb);

  -- original user still blocked by own cooldown after clear
  perform pg_temp.set_auth('authenticated', v_link_user, false);
  b1 := pg_temp.expect_error($q$select public.set_my_game_link(1011,'999001122','Back')$q$, '23514');
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values ('original_user_still_blocked_by_cooldown_after_clear', b1, '{}'::jsonb);

  -- conflict when UID is currently held by another user
  perform pg_temp.set_auth('authenticated', v_link_user, false);
  update public.game_profiles set uid_change_available_at = statement_timestamp() - interval '1 second' where user_id = v_link_user;
  b1 := pg_temp.expect_error($q$select public.set_my_game_link(1011,'999001122','x')$q$, '23505');
  perform pg_temp.reset_auth();
  insert into huy68_rpc_results values ('held_uid_conflict_rejected', b1, '{}'::jsonb);

  -- game_profiles private columns still blocked
  insert into huy68_rpc_results values
    ('game_profiles_uid_column_still_blocked_for_authenticated',
      not has_column_privilege('authenticated','public.game_profiles','game_uid','SELECT')
      and not has_column_privilege('authenticated','public.game_profiles','world_id','SELECT')
      and not has_column_privilege('anon','public.game_profiles','game_uid','SELECT'),
      '{}'::jsonb);
end $$;

select step, ok, detail from huy68_rpc_results order by step;
rollback;
