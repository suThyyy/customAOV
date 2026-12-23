-- ALREADY APPLIED TO PROD (DO NOT REPLAY)
-- Project: mbgiwrocfacxianindfp (Supabase, ap-northeast-1)
-- Applied at: 2026-12-22 via Supabase MCP apply_migration name=game_match_history_v1
-- Source: customaov-platform/database/migrations/0003_game-match-history-v1.sql @ 045e068 (kept as history in platform repo)
-- Verification: rollback seed test PASS; post-apply checks PASS (counts unchanged, RLS anon denied, dim_lanes public read, 2 legacy UIDs backfilled world_id=1011)
-- Ledger/backfill only: prod had no prior Drizzle/Supabase migration-history table. This file records the already-applied schema change.
-- DO NOT APPLY/REPLAY on prod. Any future schema change goes in a new migration file.
--
-- HUY-65: Match history v1.0 (game_*), UID link context, stats.
-- An toÃ n vá»›i dá»¯ liá»‡u hiá»‡n cÃ³. KhÃ´ng DROP báº£ng legacy (matches/match_details/dim_heroes/dim_items).
-- Pháº§n phá»¥ thuá»™c báº£ng Supabase (game_profiles/game_players/series_games/rooms/room_members/...)
-- Ä‘Æ°á»£c bá»c Ä‘iá»u kiá»‡n Ä‘á»ƒ migration váº«n cháº¡y Ä‘Æ°á»£c trÃªn PGlite/local dev cá»§a Fastify.


DO 
BEGIN
  IF to_regclass('public.game_matches') IS NOT NULL
     AND to_regclass('public.game_match_links') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM pg_policies
       WHERE schemaname = 'public' AND tablename = 'dim_lanes' AND policyname = 'dim_lanes_read'
     )
  THEN
    RAISE EXCEPTION '20261222_01_game_match_history_v1 already applied (HUY-65, 2026-12-22). DO NOT REPLAY.';
  END IF;
END ;
-- ---------------------------------------------------------------------------
-- 1) Danh má»¥c lane (má»›i, Ä‘á»™c láº­p)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.dim_lanes (
  id smallint PRIMARY KEY,
  name text NOT NULL
);--> statement-breakpoint

INSERT INTO public.dim_lanes (id, name) VALUES
  (1, 'Caesar'),
  (2, 'AD'),
  (3, 'Giá»¯a'),
  (4, 'Trá»£ thá»§'),
  (5, 'Rá»«ng')
ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 2) Má»Ÿ rá»™ng danh má»¥c hiá»‡n cÃ³ (náº¿u báº£ng tá»“n táº¡i trÃªn mÃ´i trÆ°á»ng nÃ y)
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.dim_heroes') IS NOT NULL THEN
    ALTER TABLE public.dim_heroes ADD COLUMN IF NOT EXISTS game_hero_id int;
    ALTER TABLE public.dim_heroes ADD COLUMN IF NOT EXISTS slug text;
    ALTER TABLE public.dim_heroes ADD COLUMN IF NOT EXISTS avatar_url text;
    ALTER TABLE public.dim_heroes ADD COLUMN IF NOT EXISTS roles text[] NOT NULL DEFAULT '{}';
    ALTER TABLE public.dim_heroes ADD COLUMN IF NOT EXISTS skins_count int;
    CREATE UNIQUE INDEX IF NOT EXISTS dim_heroes_game_hero_id_key
      ON public.dim_heroes (game_hero_id);
  END IF;

  IF to_regclass('public.dim_items') IS NOT NULL THEN
    ALTER TABLE public.dim_items ADD COLUMN IF NOT EXISTS game_item_id int;
    ALTER TABLE public.dim_items ADD COLUMN IF NOT EXISTS slug text;
    ALTER TABLE public.dim_items ADD COLUMN IF NOT EXISTS icon_url text;
    ALTER TABLE public.dim_items ADD COLUMN IF NOT EXISTS category text;
    ALTER TABLE public.dim_items ADD COLUMN IF NOT EXISTS price_gold int;
    CREATE UNIQUE INDEX IF NOT EXISTS dim_items_game_item_id_key
      ON public.dim_items (game_item_id);
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 3) Báº£ng tráº­n provider (game_*)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.game_matches (
  match_id text PRIMARY KEY,
  provider text NOT NULL DEFAULT 'aov',
  world_id int,
  desk_id bigint,
  desk_seq bigint,
  game_type int,
  game_type_name text,
  map_id int,
  map_type int,
  start_time timestamptz NOT NULL,
  duration_sec int NOT NULL,
  win_camp smallint NOT NULL CHECK (win_camp IN (1, 2)),
  is_bot_match boolean NOT NULL DEFAULT false,
  is_ai_mode boolean NOT NULL DEFAULT false,
  is_warm_battle boolean NOT NULL DEFAULT false,
  player_count smallint,
  imported_at timestamptz NOT NULL DEFAULT now()
);--> statement-breakpoint

CREATE TABLE IF NOT EXISTS public.game_match_players (
  match_id text NOT NULL REFERENCES public.game_matches(match_id) ON DELETE CASCADE,
  uid text NOT NULL,
  world_id int NOT NULL,
  name text NOT NULL,
  camp smallint NOT NULL CHECK (camp IN (1, 2)),
  win boolean NOT NULL,
  result text GENERATED ALWAYS AS (CASE WHEN win THEN 'WIN' ELSE 'LOSS' END) STORED,
  hero_id int,
  hero_name text,
  skin_id int,
  hero_level smallint,
  player_level smallint,
  lane smallint REFERENCES public.dim_lanes(id),
  kill int,
  death int,
  assist int,
  gold int,
  damage_to_hero int,
  damage_taken_from_hero int,
  damage_to_turret int,
  mvp text,
  is_mvp boolean,
  mvp_score numeric(5, 1),
  mvp_score_raw int,
  badges text[] NOT NULL DEFAULT '{}',
  rongyu_flag bigint,
  PRIMARY KEY (match_id, uid)
);--> statement-breakpoint

CREATE INDEX IF NOT EXISTS game_match_players_uid_world_idx
  ON public.game_match_players (uid, world_id);--> statement-breakpoint
CREATE INDEX IF NOT EXISTS game_match_players_match_camp_idx
  ON public.game_match_players (match_id, camp);--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.dim_heroes') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'dim_heroes' AND column_name = 'game_hero_id'
     )
     AND NOT EXISTS (
       SELECT 1 FROM pg_constraint WHERE conname = 'game_match_players_hero_id_fkey'
     )
  THEN
    ALTER TABLE public.game_match_players
      ADD CONSTRAINT game_match_players_hero_id_fkey
      FOREIGN KEY (hero_id) REFERENCES public.dim_heroes(game_hero_id)
      DEFERRABLE INITIALLY DEFERRED;
  END IF;
END $$;--> statement-breakpoint

CREATE TABLE IF NOT EXISTS public.game_match_equips (
  match_id text NOT NULL,
  uid text NOT NULL,
  slot smallint NOT NULL,
  item_id int,
  count smallint NOT NULL DEFAULT 1 CHECK (count > 0),
  PRIMARY KEY (match_id, uid, slot),
  FOREIGN KEY (match_id, uid) REFERENCES public.game_match_players(match_id, uid) ON DELETE CASCADE
);--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.dim_items') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'dim_items' AND column_name = 'game_item_id'
     )
     AND NOT EXISTS (
       SELECT 1 FROM pg_constraint WHERE conname = 'game_match_equips_item_id_fkey'
     )
  THEN
    ALTER TABLE public.game_match_equips
      ADD CONSTRAINT game_match_equips_item_id_fkey
      FOREIGN KEY (item_id) REFERENCES public.dim_items(game_item_id)
      DEFERRABLE INITIALLY DEFERRED;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 4) LiÃªn káº¿t UID/profile (Supabase game tables)
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.game_profiles') IS NOT NULL THEN
    ALTER TABLE public.game_profiles ADD COLUMN IF NOT EXISTS world_id int;
    -- Owner quyáº¿t Ä‘á»‹nh 21/12: backfill world_id=1011 cho UID cÅ© thiáº¿u world.
    UPDATE public.game_profiles
    SET world_id = 1011
    WHERE game_uid IS NOT NULL AND world_id IS NULL;
    CREATE UNIQUE INDEX IF NOT EXISTS game_profiles_server_uid_key
      ON public.game_profiles (coalesce(world_id, 0), game_uid)
      WHERE game_uid IS NOT NULL;
  END IF;
END $$;--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.game_players') IS NOT NULL THEN
    ALTER TABLE public.game_players ADD COLUMN IF NOT EXISTS game_uid text;
    ALTER TABLE public.game_players ADD COLUMN IF NOT EXISTS world_id int;
    CREATE INDEX IF NOT EXISTS game_players_uid_world_idx
      ON public.game_players (game_uid, world_id) WHERE game_uid IS NOT NULL;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 5) Bá»‘i cáº£nh vÃ¡n + liÃªn káº¿t tráº­n
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.game_context (
  game_id uuid PRIMARY KEY,
  room_id uuid NOT NULL,
  series_id uuid NOT NULL,
  best_of int,
  mode text NOT NULL CHECK (mode IN ('fun', 'tryhard', 'tournament', 'unspecified')),
  community_id uuid,
  tournament_id uuid,
  node_id text,
  team_a_id uuid,
  team_b_id uuid,
  sync_status text NOT NULL DEFAULT 'pending'
    CHECK (sync_status IN ('pending', 'matched', 'not_found', 'needs_review', 'error')),
  uid_hits smallint,
  attempts int NOT NULL DEFAULT 0,
  checked_at timestamptz,
  last_error text
);--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.series_games') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'game_context_game_id_fkey')
  THEN
    ALTER TABLE public.game_context
      ADD CONSTRAINT game_context_game_id_fkey
      FOREIGN KEY (game_id) REFERENCES public.series_games(id) ON DELETE CASCADE;
  END IF;
END $$;--> statement-breakpoint

CREATE TABLE IF NOT EXISTS public.game_match_links (
  game_id uuid PRIMARY KEY,
  match_id text NOT NULL UNIQUE REFERENCES public.game_matches(match_id),
  blue_team text NOT NULL CHECK (blue_team IN ('a', 'b')),
  manual boolean NOT NULL DEFAULT false,
  linked_at timestamptz NOT NULL DEFAULT now()
);--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.series_games') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'game_match_links_game_id_fkey')
  THEN
    ALTER TABLE public.game_match_links
      ADD CONSTRAINT game_match_links_game_id_fkey
      FOREIGN KEY (game_id) REFERENCES public.series_games(id) ON DELETE CASCADE;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 6) Trigger snapshot bá»‘i cáº£nh + UID
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.series_games') IS NOT NULL
     AND to_regclass('public.rooms') IS NOT NULL
     AND to_regclass('public.room_series') IS NOT NULL
  THEN
    CREATE OR REPLACE FUNCTION public.snapshot_game_context()
    RETURNS trigger
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $fn$
    BEGIN
      INSERT INTO public.game_context (
        game_id, room_id, series_id, best_of, mode, community_id,
        tournament_id, node_id, team_a_id, team_b_id
      )
      SELECT
        NEW.id,
        r.id,
        s.id,
        s.best_of,
        CASE
          WHEN r.competition_tournament_id IS NOT NULL THEN 'tournament'
          ELSE COALESCE(r.play_style, 'unspecified')
        END,
        COALESCE(t.community_id, e.community_id),
        r.competition_tournament_id,
        r.competition_node_id,
        r.competition_team_a_id,
        r.competition_team_b_id
      FROM public.room_series s
      JOIN public.rooms r ON r.id = s.room_id
      LEFT JOIN public.community_events e ON e.id = r.community_event_id
      LEFT JOIN public.competition_tournaments t ON t.id = r.competition_tournament_id
      WHERE s.id = NEW.series_id
      ON CONFLICT (game_id) DO NOTHING;
      RETURN NEW;
    END;
    $fn$;

    DROP TRIGGER IF EXISTS series_games_context ON public.series_games;
    CREATE TRIGGER series_games_context
    AFTER INSERT ON public.series_games
    FOR EACH ROW EXECUTE FUNCTION public.snapshot_game_context();
  END IF;
END $$;--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.game_players') IS NOT NULL
     AND to_regclass('public.room_members') IS NOT NULL
     AND to_regclass('public.game_profiles') IS NOT NULL
  THEN
    CREATE OR REPLACE FUNCTION public.snapshot_player_uid()
    RETURNS trigger
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $fn$
    BEGIN
      SELECT p.game_uid, p.world_id
      INTO NEW.game_uid, NEW.world_id
      FROM public.room_members m
      JOIN public.game_profiles p ON p.user_id = m.user_id
      WHERE m.id = NEW.member_id
        AND p.game_uid IS NOT NULL;
      RETURN NEW;
    END;
    $fn$;

    DROP TRIGGER IF EXISTS game_players_uid ON public.game_players;
    CREATE TRIGGER game_players_uid
    BEFORE INSERT ON public.game_players
    FOR EACH ROW EXECUTE FUNCTION public.snapshot_player_uid();
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 7) RPC/functions: link/unlink UID
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.game_profiles') IS NOT NULL THEN
    EXECUTE $link$
      CREATE OR REPLACE FUNCTION public.link_game_uid(
        p_user uuid,
        p_world int,
        p_uid text,
        p_name text DEFAULT NULL
      )
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $body$
      DECLARE
        g public.game_profiles%ROWTYPE;
      BEGIN
        IF p_uid IS NULL OR p_uid !~ '^[0-9]+$' OR p_world IS NULL OR p_world <= 0 THEN
          RAISE EXCEPTION 'UID hoáº·c mÃ¡y chá»§ khÃ´ng há»£p lá»‡';
        END IF;

        INSERT INTO public.game_profiles (user_id, ingame_name)
        VALUES (p_user, COALESCE(NULLIF(p_name, ''), p_uid))
        ON CONFLICT (user_id) DO NOTHING;

        SELECT * INTO g
        FROM public.game_profiles
        WHERE user_id = p_user
        FOR UPDATE;

        IF g.game_uid = p_uid AND g.world_id = p_world THEN
          IF p_name IS NOT NULL AND NULLIF(p_name, '') IS NOT NULL THEN
            UPDATE public.game_profiles SET ingame_name = p_name WHERE id = g.id;
          END IF;
          RETURN;
        END IF;

        IF g.uid_change_available_at IS NOT NULL AND g.uid_change_available_at > now() THEN
          RAISE EXCEPTION 'ÄÆ°á»£c Ä‘á»•i UID sau %', g.uid_change_available_at;
        END IF;

        UPDATE public.game_profiles
        SET game_uid = p_uid,
            world_id = p_world,
            ingame_name = COALESCE(NULLIF(p_name, ''), ingame_name, p_uid),
            uid_changed_at = now(),
            uid_change_available_at = now() + interval '15 days'
        WHERE id = g.id;
      END;
      $body$;
    $link$;

    EXECUTE $unlink$
      CREATE OR REPLACE FUNCTION public.unlink_game_uid(p_user uuid)
      RETURNS void
      LANGUAGE sql
      SECURITY DEFINER
      SET search_path = public
      AS $body$
        UPDATE public.game_profiles
        SET game_uid = NULL,
            world_id = NULL
        WHERE user_id = p_user;
        -- Giá»¯ uid_change_available_at (khÃ´ng reset má»‘c 15 ngÃ y).
      $body$;
    $unlink$;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 8) Import tráº­n provider + map equip
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.map_equip(p_game_id int, p_slug text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF to_regclass('public.dim_items') IS NULL THEN
    RAISE EXCEPTION 'dim_items khÃ´ng tá»“n táº¡i';
  END IF;
  -- Náº¿u cÃ³ dÃ²ng táº¡m game-<id> thÃ¬ bá» Ä‘á»ƒ trÃ¡nh Ä‘á»¥ng unique.
  DELETE FROM public.dim_items WHERE slug = 'game-' || p_game_id::text AND game_item_id IS NULL;
  UPDATE public.dim_items SET game_item_id = p_game_id WHERE slug = p_slug;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'KhÃ´ng cÃ³ trang bá»‹ %', p_slug;
  END IF;
END;
$$;--> statement-breakpoint

CREATE OR REPLACE FUNCTION public.import_matches(payload jsonb)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  m jsonb;
  p jsonb;
  e jsonb;
  n int := 0;
  v_match_id text;
BEGIN
  FOR m IN SELECT * FROM jsonb_array_elements(COALESCE(payload->'matches', '[]'::jsonb))
  LOOP
    IF (m->>'game_type')::int IS DISTINCT FROM 6 THEN
      CONTINUE; -- chá»‰ lÆ°u Äáº¥u TÃ¹y Chá»n 5v5
    END IF;

    v_match_id := m->>'match_id';
    IF v_match_id IS NULL OR v_match_id = '' THEN
      CONTINUE;
    END IF;

    INSERT INTO public.game_matches (
      match_id, provider, world_id, desk_id, desk_seq, game_type, game_type_name,
      map_id, map_type, start_time, duration_sec, win_camp,
      is_bot_match, is_ai_mode, is_warm_battle, player_count
    ) VALUES (
      v_match_id,
      'aov',
      NULLIF(payload->>'logic_world_id', '')::int,
      NULLIF(m->>'desk_id', '')::bigint,
      NULLIF(m->>'desk_seq', '')::bigint,
      NULLIF(m->>'game_type', '')::int,
      m->>'game_type_name',
      NULLIF(m->>'map_id', '')::int,
      NULLIF(m->>'map_type', '')::int,
      to_timestamp((m->>'start_time')::bigint),
      NULLIF(m->>'duration_sec', '')::int,
      NULLIF(m->>'win_camp', '')::smallint,
      COALESCE((m->>'is_bot_match')::boolean, false),
      COALESCE((m->>'is_ai_mode')::boolean, false),
      COALESCE((m->>'is_warm_battle')::boolean, false),
      NULLIF(m->>'player_count', '')::smallint
    )
    ON CONFLICT (match_id) DO NOTHING;

    IF NOT FOUND THEN
      CONTINUE; -- tráº­n Ä‘Ã£ cÃ³
    END IF;
    n := n + 1;

    FOR p IN
      SELECT * FROM jsonb_array_elements(COALESCE(m->'team_blue', '[]'::jsonb))
      UNION ALL
      SELECT * FROM jsonb_array_elements(COALESCE(m->'team_red', '[]'::jsonb))
    LOOP
      -- Ä‘áº£m báº£o hero cÃ³ game_hero_id (táº¡o dÃ²ng táº¡m náº¿u thiáº¿u)
      IF to_regclass('public.dim_heroes') IS NOT NULL AND NULLIF(p->>'hero_id', '') IS NOT NULL THEN
        IF NOT EXISTS (
          SELECT 1 FROM public.dim_heroes WHERE game_hero_id = (p->>'hero_id')::int
        ) THEN
          INSERT INTO public.dim_heroes (hero_name, primary_role, game_hero_id)
          VALUES (
            COALESCE(NULLIF(p->>'hero_name', ''), 'hero-' || (p->>'hero_id')),
            'unknown',
            (p->>'hero_id')::int
          )
          ON CONFLICT DO NOTHING;
        END IF;
      END IF;

      INSERT INTO public.game_match_players (
        match_id, uid, world_id, name, camp, win,
        hero_id, hero_name, skin_id, hero_level, player_level, lane,
        kill, death, assist, gold,
        damage_to_hero, damage_taken_from_hero, damage_to_turret,
        mvp, is_mvp, mvp_score, mvp_score_raw, badges, rongyu_flag
      ) VALUES (
        v_match_id,
        p->>'uid',
        NULLIF(p->>'world_id', '')::int,
        COALESCE(p->>'name', ''),
        NULLIF(p->>'camp', '')::smallint,
        COALESCE((p->>'win')::boolean, false),
        NULLIF(p->>'hero_id', '')::int,
        p->>'hero_name',
        NULLIF(p->>'skin_id', '')::int,
        NULLIF(p->>'hero_level', '')::smallint,
        NULLIF(p->>'player_level', '')::smallint,
        NULLIF(p->>'lane', '')::smallint,
        NULLIF(p->>'kill', '')::int,
        NULLIF(p->>'death', '')::int,
        NULLIF(p->>'assist', '')::int,
        NULLIF(p->>'gold', '')::int,
        NULLIF(p->>'damage_to_hero', '')::int,
        NULLIF(p->>'damage_taken_from_hero', '')::int,
        NULLIF(p->>'damage_to_turret', '')::int,
        p->>'mvp',
        (p->>'is_mvp')::boolean,
        NULLIF(p->>'mvp_score', '')::numeric(5,1),
        NULLIF(p->>'mvp_score_raw', '')::int,
        COALESCE(ARRAY(SELECT jsonb_array_elements_text(COALESCE(p->'badges', '[]'::jsonb))), '{}'),
        NULLIF(p->>'rongyu_flag', '')::bigint
      )
      ON CONFLICT (match_id, uid) DO NOTHING;

      FOR e IN
        SELECT value, ordinality AS slot
        FROM jsonb_array_elements(COALESCE(p->'equips', '[]'::jsonb)) WITH ORDINALITY
      LOOP
        IF to_regclass('public.dim_items') IS NOT NULL AND NULLIF(e.value->>'id', '') IS NOT NULL THEN
          IF NOT EXISTS (
            SELECT 1 FROM public.dim_items WHERE game_item_id = (e.value->>'id')::int
          ) THEN
            INSERT INTO public.dim_items (item_name, game_item_id)
            VALUES ('item-' || (e.value->>'id'), (e.value->>'id')::int)
            ON CONFLICT DO NOTHING;
          END IF;
        END IF;

        INSERT INTO public.game_match_equips (match_id, uid, slot, item_id, count)
        VALUES (
          v_match_id,
          p->>'uid',
          e.slot::smallint,
          NULLIF(e.value->>'id', '')::int,
          COALESCE(NULLIF(e.value->>'count', '')::smallint, 1)
        )
        ON CONFLICT (match_id, uid, slot) DO NOTHING;
      END LOOP;
    END LOOP;
  END LOOP;

  RETURN n;
END;
$$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 9) Sync game (Ä‘á»‘i chiáº¿u tráº­n provider vá»›i vÃ¡n CustomAOV)
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.series_games') IS NOT NULL
     AND to_regclass('public.game_players') IS NOT NULL THEN
    EXECUTE $sync$
      CREATE OR REPLACE FUNCTION public.sync_game(
        p_game uuid,
        p_payload jsonb,
        p_match_id text DEFAULT NULL,
        p_blue_team text DEFAULT NULL
      )
      RETURNS text
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $body$
      DECLARE
  g public.series_games%ROWTYPE;
  m jsonb;
  found_m jsonb;
  found_side text;
  side text;
  n int := 0;
  hits int;
  wrong int;
  best int;
  v_status text;
BEGIN
  SELECT * INTO g FROM public.series_games WHERE id = p_game FOR UPDATE;
  IF g.id IS NULL OR g.cancelled_at IS NOT NULL THEN
    RETURN 'skipped';
  END IF;

  IF EXISTS (SELECT 1 FROM public.game_match_links WHERE game_id = p_game) THEN
    RETURN 'matched';
  END IF;

  IF (p_match_id IS NULL) <> (p_blue_team IS NULL) THEN
    RAISE EXCEPTION 'Cáº§n cáº£ match_id vÃ  blue_team';
  END IF;
  IF p_blue_team IS NOT NULL AND p_blue_team NOT IN ('a', 'b') THEN
    RAISE EXCEPTION 'blue_team khÃ´ng há»£p lá»‡';
  END IF;

  FOR m IN SELECT * FROM jsonb_array_elements(COALESCE(p_payload->'matches', '[]'::jsonb))
  LOOP
    CONTINUE WHEN (m->>'game_type')::int IS DISTINCT FROM 6
      OR (m->>'player_count')::int <> 10
      OR COALESCE((m->>'is_bot_match')::boolean, false)
      OR COALESCE((m->>'is_ai_mode')::boolean, false)
      OR COALESCE((m->>'is_warm_battle')::boolean, false);
    CONTINUE WHEN EXISTS (
      SELECT 1 FROM public.game_match_links WHERE match_id = m->>'match_id'
    );

    IF p_match_id IS NOT NULL THEN
      IF m->>'match_id' = p_match_id THEN
        found_m := m;
        found_side := p_blue_team;
        n := 1;
      END IF;
      CONTINUE;
    END IF;

    -- Owner chá»‘t 21/12: cá»­a sá»• Â±30 phÃºt.
    CONTINUE WHEN to_timestamp((m->>'start_time')::bigint)
        < g.started_at - interval '30 minutes'
      OR to_timestamp((m->>'start_time')::bigint + COALESCE((m->>'duration_sec')::int, 0))
        > COALESCE(g.confirmed_at, g.ended_at, g.started_at + interval '3 hours') + interval '30 minutes';

    FOREACH side IN ARRAY ARRAY['a', 'b']
    LOOP
      SELECT
        count(*) FILTER (WHERE gp.team = x.team),
        count(*) FILTER (WHERE gp.team <> x.team)
      INTO hits, wrong
      FROM (
        SELECT
          p->>'uid' AS uid,
          NULLIF(p->>'world_id', '')::int AS world_id,
          CASE
            WHEN (p->>'camp')::int = 1 THEN side
            WHEN side = 'a' THEN 'b'
            ELSE 'a'
          END AS team
        FROM jsonb_array_elements(
          COALESCE(m->'team_blue', '[]'::jsonb) || COALESCE(m->'team_red', '[]'::jsonb)
        ) p
      ) x
      JOIN public.game_players gp
        ON gp.game_id = p_game
       AND gp.game_uid = x.uid
       AND gp.world_id IS NOT DISTINCT FROM x.world_id;

      IF hits >= 3 AND hits > wrong THEN
        found_m := m;
        found_side := side;
        best := hits;
        n := n + 1;
      END IF;
    END LOOP;
  END LOOP;

  v_status := CASE
    WHEN n = 1 THEN 'matched'
    WHEN n > 1 THEN 'needs_review'
    ELSE 'not_found'
  END;

  IF n = 1 THEN
    PERFORM public.import_matches(
      jsonb_build_object(
        'logic_world_id', p_payload->'logic_world_id',
        'matches', jsonb_build_array(found_m)
      )
    );

    INSERT INTO public.game_match_links (game_id, match_id, blue_team, manual)
    VALUES (p_game, found_m->>'match_id', found_side, p_match_id IS NOT NULL)
    ON CONFLICT (game_id) DO NOTHING;

    IF NOT FOUND THEN
      v_status := 'matched';
    END IF;
  END IF;

  UPDATE public.game_context
  SET sync_status = v_status,
      uid_hits = best,
      attempts = attempts + 1,
      checked_at = now(),
      last_error = CASE WHEN v_status = 'error' THEN last_error ELSE NULL END
  WHERE game_id = p_game;

  RETURN v_status;
      END;
      $body$;
    $sync$;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 10) View v_player_games + profile_stats
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regclass('public.game_players') IS NOT NULL
     AND to_regclass('public.series_games') IS NOT NULL
     AND to_regclass('public.game_context') IS NOT NULL
     AND to_regclass('public.room_members') IS NOT NULL
  THEN
    EXECUTE $view$
      CREATE OR REPLACE VIEW public.v_player_games
      WITH (security_invoker = true)
      AS
      WITH stats AS (
        SELECT
          d.*,
          sum(d.kill) OVER t AS team_kill,
          sum(d.death) OVER t AS team_death,
          sum(d.gold) OVER t AS team_gold,
          sum(d.damage_to_hero) OVER t AS team_damage,
          sum(d.damage_taken_from_hero) OVER t AS team_taken,
          sum(d.damage_to_turret) OVER t AS team_turret,
          count(*) OVER t AS team_size
        FROM public.game_match_players d
        WINDOW t AS (PARTITION BY d.match_id, d.camp)
      )
      SELECT
        rm.user_id,
        gp.member_id,
        g.id AS game_id,
        g.game_no,
        g.started_at,
        c.room_id,
        c.series_id,
        c.best_of,
        c.mode,
        c.community_id,
        c.tournament_id,
        CASE gp.team WHEN 'a' THEN c.team_a_id ELSE c.team_b_id END AS team_id,
        gp.team,
        g.winner,
        (g.winner = gp.team) AS won,
        c.sync_status,
        l.match_id,
        COALESCE(
          g.winner <> CASE m.win_camp
            WHEN 1 THEN l.blue_team
            ELSE CASE l.blue_team WHEN 'a' THEN 'b' ELSE 'a' END
          END,
          false
        ) AS result_conflict,
        CASE d.camp WHEN 1 THEN 'blue' WHEN 2 THEN 'red' END AS color,
        d.hero_id,
        d.lane,
        m.duration_sec,
        d.kill,
        d.death,
        d.assist,
        d.gold,
        d.damage_to_hero,
        d.damage_taken_from_hero,
        d.damage_to_turret,
        d.mvp,
        d.is_mvp,
        d.mvp_score,
        CASE WHEN d.team_size = 5 THEN d.team_kill END AS team_kill,
        CASE WHEN d.team_size = 5 THEN d.team_death END AS team_death,
        CASE WHEN d.team_size = 5 THEN d.team_gold END AS team_gold,
        CASE WHEN d.team_size = 5 THEN d.team_damage END AS team_damage,
        CASE WHEN d.team_size = 5 THEN d.team_taken END AS team_taken,
        CASE WHEN d.team_size = 5 THEN d.team_turret END AS team_turret
      FROM public.game_players gp
      JOIN public.series_games g ON g.id = gp.game_id AND g.cancelled_at IS NULL
      JOIN public.game_context c ON c.game_id = g.id
      JOIN public.room_members rm ON rm.id = gp.member_id
      LEFT JOIN public.game_match_links l ON l.game_id = g.id
      LEFT JOIN public.game_matches m ON m.match_id = l.match_id
      LEFT JOIN stats d
        ON d.match_id = l.match_id
       AND d.uid = gp.game_uid
       AND d.world_id IS NOT DISTINCT FROM gp.world_id
       AND gp.team = CASE d.camp
         WHEN 1 THEN l.blue_team
         ELSE CASE l.blue_team WHEN 'a' THEN 'b' ELSE 'a' END
       END
      WHERE rm.user_id IS NOT NULL
    $view$;
  END IF;
END $$;--> statement-breakpoint

DO $$
BEGIN
  IF to_regclass('public.v_player_games') IS NOT NULL THEN
    EXECUTE $fn$
      CREATE OR REPLACE FUNCTION public.profile_stats(
        p_user uuid,
        p_modes text[] DEFAULT NULL,
        p_from timestamptz DEFAULT NULL,
        p_to timestamptz DEFAULT NULL,
        p_hero int DEFAULT NULL,
        p_lane int DEFAULT NULL,
        p_last int DEFAULT NULL,
        p_community uuid DEFAULT NULL,
        p_team uuid DEFAULT NULL,
        p_tournament uuid DEFAULT NULL,
        p_bo int DEFAULT NULL,
        p_color text DEFAULT NULL,
        p_won boolean DEFAULT NULL,
        p_mvp boolean DEFAULT NULL
      )
      RETURNS jsonb
      LANGUAGE sql
      STABLE
      SECURITY DEFINER
      SET search_path = public
      AS $body$
        WITH f AS (
          SELECT *
          FROM public.v_player_games
          WHERE user_id = p_user
            AND (p_modes IS NULL OR mode = ANY(p_modes))
            AND (p_from IS NULL OR started_at >= p_from)
            AND (p_to IS NULL OR started_at < p_to)
            AND (p_hero IS NULL OR hero_id = p_hero)
            AND (p_lane IS NULL OR lane = p_lane)
            AND (p_community IS NULL OR community_id = p_community)
            AND (p_team IS NULL OR team_id = p_team)
            AND (p_tournament IS NULL OR tournament_id = p_tournament)
            AND (p_bo IS NULL OR best_of = p_bo)
            AND (p_color IS NULL OR color = p_color)
            AND (p_won IS NULL OR won = p_won)
            AND (p_mvp IS NULL OR is_mvp = p_mvp)
          ORDER BY started_at DESC, game_no DESC
          LIMIT p_last
        ),
        s AS (
          SELECT *
          FROM f
          WHERE kill IS NOT NULL
            AND NOT result_conflict
        )
        SELECT jsonb_build_object(
          'games', (SELECT count(*) FROM f),
          'games_with_stats', (SELECT count(*) FROM s),
          'record_rate', (
            SELECT round(100.0 * count(*) FILTER (WHERE kill IS NOT NULL) / NULLIF(count(*), 0), 1)
            FROM f
          ),
          'win_rate', (
            SELECT round(100.0 * count(*) FILTER (WHERE won) / NULLIF(count(won), 0), 1)
            FROM f
            WHERE NOT result_conflict
          ),
          'results', (SELECT count(won) FROM f WHERE NOT result_conflict),
          'overview', (
            SELECT jsonb_build_object(
              'kills', sum(kill),
              'deaths', sum(death),
              'assists', sum(assist),
              'deathless_games', count(*) FILTER (WHERE death = 0),
              'kda', round(
                (sum(kill) + sum(assist))::numeric / CASE
                  WHEN count(*) > 0 THEN greatest(1, sum(death))
                END,
                2
              ),
              'combat_join', round(
                100.0 * sum(kill + assist) FILTER (WHERE team_kill IS NOT NULL) / NULLIF(sum(team_kill), 0),
                1
              ),
              'kill_share', round(
                100.0 * sum(kill) FILTER (WHERE team_kill IS NOT NULL) / NULLIF(sum(team_kill), 0),
                1
              ),
              'death_share', round(
                100.0 * sum(death) FILTER (WHERE team_death IS NOT NULL) / NULLIF(sum(team_death), 0),
                1
              ),
              'gpm', round(
                60.0 * sum(gold) / NULLIF(sum(duration_sec) FILTER (WHERE gold IS NOT NULL), 0),
                1
              ),
              'dpm', round(
                60.0 * sum(damage_to_hero) / NULLIF(sum(duration_sec) FILTER (WHERE damage_to_hero IS NOT NULL), 0),
                1
              ),
              'taken_pm', round(
                60.0 * sum(damage_taken_from_hero) / NULLIF(sum(duration_sec) FILTER (WHERE damage_taken_from_hero IS NOT NULL), 0),
                1
              ),
              'turret_pm', round(
                60.0 * sum(damage_to_turret) / NULLIF(sum(duration_sec) FILTER (WHERE damage_to_turret IS NOT NULL), 0),
                1
              ),
              'gold_efficiency', round(
                1000.0 * sum(damage_to_hero) FILTER (WHERE gold IS NOT NULL) / NULLIF(sum(gold) FILTER (WHERE damage_to_hero IS NOT NULL), 0),
                1
              ),
              'gold_share', round(
                100.0 * sum(gold) FILTER (WHERE team_gold IS NOT NULL) / NULLIF(sum(team_gold), 0),
                1
              ),
              'damage_share', round(
                100.0 * sum(damage_to_hero) FILTER (WHERE team_damage IS NOT NULL) / NULLIF(sum(team_damage), 0),
                1
              ),
              'taken_share', round(
                100.0 * sum(damage_taken_from_hero) FILTER (WHERE team_taken IS NOT NULL) / NULLIF(sum(team_taken), 0),
                1
              ),
              'turret_share', round(
                100.0 * sum(damage_to_turret) FILTER (WHERE team_turret IS NOT NULL) / NULLIF(sum(team_turret), 0),
                1
              ),
              'avg_score', round(avg(mvp_score), 2),
              'max_score', max(mvp_score),
              'min_score', min(mvp_score),
              'win_mvp', count(*) FILTER (WHERE mvp = 'WIN_MVP'),
              'lose_mvp', count(*) FILTER (WHERE mvp = 'LOSE_MVP'),
              'avg_duration_sec', round(avg(duration_sec)),
              'heroes', count(DISTINCT hero_id),
              'top_lane', mode() WITHIN GROUP (ORDER BY lane)
            )
            FROM s
          )
        )
      $body$;
    $fn$;
  END IF;
END $$;--> statement-breakpoint

-- ---------------------------------------------------------------------------
-- 11) RLS / grants
-- ---------------------------------------------------------------------------
ALTER TABLE public.dim_lanes ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE public.game_matches ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE public.game_match_players ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE public.game_match_equips ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE public.game_context ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE public.game_match_links ENABLE ROW LEVEL SECURITY;--> statement-breakpoint

DO $$
DECLARE
  has_anon boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon');
  has_auth boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated');
  has_service boolean := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role');
  f text;
BEGIN
  -- danh má»¥c lane: ai cÅ©ng Ä‘á»c Ä‘Æ°á»£c (giá»‘ng dim_* public).
  IF has_anon THEN
    EXECUTE 'GRANT SELECT ON public.dim_lanes TO anon';
  END IF;
  IF has_auth THEN
    EXECUTE 'GRANT SELECT ON public.dim_lanes TO authenticated';
  END IF;
  IF has_anon AND has_auth AND NOT EXISTS (
    SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'dim_lanes' AND policyname = 'dim_lanes_read'
  ) THEN
    EXECUTE 'CREATE POLICY dim_lanes_read ON public.dim_lanes FOR SELECT TO anon, authenticated USING (true)';
  END IF;

  -- báº£ng tráº­n/context/link: chá»‰ service_role (backend kiá»ƒm quyá»n trÆ°á»›c khi tráº£).
  IF has_anon THEN
    EXECUTE 'REVOKE ALL ON public.game_matches FROM anon';
    EXECUTE 'REVOKE ALL ON public.game_match_players FROM anon';
    EXECUTE 'REVOKE ALL ON public.game_match_equips FROM anon';
    EXECUTE 'REVOKE ALL ON public.game_context FROM anon';
    EXECUTE 'REVOKE ALL ON public.game_match_links FROM anon';
  END IF;
  IF has_auth THEN
    EXECUTE 'REVOKE ALL ON public.game_matches FROM authenticated';
    EXECUTE 'REVOKE ALL ON public.game_match_players FROM authenticated';
    EXECUTE 'REVOKE ALL ON public.game_match_equips FROM authenticated';
    EXECUTE 'REVOKE ALL ON public.game_context FROM authenticated';
    EXECUTE 'REVOKE ALL ON public.game_match_links FROM authenticated';
  END IF;
  IF has_service THEN
    EXECUTE 'GRANT ALL ON public.game_matches TO service_role';
    EXECUTE 'GRANT ALL ON public.game_match_players TO service_role';
    EXECUTE 'GRANT ALL ON public.game_match_equips TO service_role';
    EXECUTE 'GRANT ALL ON public.game_context TO service_role';
    EXECUTE 'GRANT ALL ON public.game_match_links TO service_role';
  END IF;

  -- view: chá»‰ service_role (API dÃ¹ng service role sau khi tá»± kiá»ƒm quyá»n).
  IF to_regclass('public.v_player_games') IS NOT NULL THEN
    IF has_anon THEN EXECUTE 'REVOKE ALL ON public.v_player_games FROM anon'; END IF;
    IF has_auth THEN EXECUTE 'REVOKE ALL ON public.v_player_games FROM authenticated'; END IF;
    IF has_service THEN EXECUTE 'GRANT SELECT ON public.v_player_games TO service_role'; END IF;
  END IF;

  -- functions: chá»‰ service_role.
  FOREACH f IN ARRAY ARRAY[
    'link_game_uid(uuid,int,text,text)',
    'unlink_game_uid(uuid)',
    'import_matches(jsonb)',
    'sync_game(uuid,jsonb,text,text)',
    'map_equip(int,text)',
    'profile_stats(uuid,text[],timestamptz,timestamptz,int,int,int,uuid,uuid,uuid,int,text,boolean,boolean)'
  ]
  LOOP
    IF to_regprocedure('public.' || f) IS NOT NULL THEN
      EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%s FROM PUBLIC', f);
      IF has_anon THEN EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%s FROM anon', f); END IF;
      IF has_auth THEN EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%s FROM authenticated', f); END IF;
      IF has_service THEN EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO service_role', f); END IF;
    END IF;
  END LOOP;
END $$;

