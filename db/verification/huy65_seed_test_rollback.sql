-- HUY-65 seed/test (TRANSACTION ONLY, ends with ROLLBACK, NO COMMIT)
-- Runs on prod mbgiwrocfacxianindfp. Creates temp data, tests import_matches/sync_game,
-- verifies cases (a)-(e), then ROLLBACK.
BEGIN;
SET LOCAL lock_timeout = '5s';

DROP TABLE IF EXISTS pg_temp.huy65_results;
CREATE TEMP TABLE huy65_results(step text, ok boolean, detail jsonb) ON COMMIT DROP;

DO $$
DECLARE
  v_host uuid := '1cba6ba1-7528-46ba-ae2e-9541b804013d'; -- existing auth user
  v_room uuid := 'a0650000-0000-0000-0000-000000000001';
  v_series uuid := 'a0650000-0000-0000-0000-000000000002';
  v_game uuid := 'a0650000-0000-0000-0000-000000000003';
  v_now timestamptz := now();
  v_start timestamptz := now() - interval '10 minutes';
  v_users uuid[] := ARRAY[
    'c9e3bc61-37cd-46b9-8d5a-826714926204', -- has uid 123456 / world 1011
    '708b6a82-ef38-4321-b925-d38afced35f8', -- has uid 123456789087647456745 / world 1011
    '5eed0000-0000-4000-8000-000000000001',
    '5eed0000-0000-4000-8000-000000000002',
    '5eed0000-0000-4000-8000-000000000003',
    '5eed0000-0000-4000-8000-000000000004',
    '5eed0000-0000-4000-8000-000000000005',
    '5eed0000-0000-4000-8000-000000000006',
    '5eed0000-0000-4000-8000-000000000007',
    '5eed0000-0000-4000-8000-000000000008'
  ]::uuid[];
  v_uids text[] := ARRAY[
    '123456',
    '123456789087647456745',
    '9000000001','9000000002','9000000003','9000000004','9000000005','9000000006','9000000007','9000000008'
  ];
  v_worlds int[] := ARRAY[1011,1011,9999,9999,9999,9999,9999,9999,9999,9999];
  v_member_ids uuid[] := ARRAY[
    'a0650000-0000-0000-0000-000000000101',
    'a0650000-0000-0000-0000-000000000102',
    'a0650000-0000-0000-0000-000000000103',
    'a0650000-0000-0000-0000-000000000104',
    'a0650000-0000-0000-0000-000000000105',
    'a0650000-0000-0000-0000-000000000106',
    'a0650000-0000-0000-0000-000000000107',
    'a0650000-0000-0000-0000-000000000108',
    'a0650000-0000-0000-0000-000000000109',
    'a0650000-0000-0000-0000-000000000110'
  ]::uuid[];
  i int;
  v_payload jsonb;
  v_payload_outside jsonb;
  v_payload_wrong_type jsonb;
  v_payload_bot jsonb;
  v_payload_low_hits jsonb;
  v_status text;
  v_link_count int;
  v_ctx_status text;
  v_ctx_hits int;
  v_player_count int;
  v_uid_count int;
  v_game_match_count int;
BEGIN
  -- 1) seed profiles linkage: ensure 10 users have game_uid/world_id
  FOR i IN 1..10 LOOP
    UPDATE public.game_profiles
    SET game_uid = v_uids[i], world_id = v_worlds[i]
    WHERE user_id = v_users[i];
  END LOOP;

  INSERT INTO huy65_results(step, ok, detail)
  SELECT 'seed_profiles_linked', count(*) = 10,
         jsonb_build_object('linked', count(*))
  FROM public.game_profiles
  WHERE user_id = ANY(v_users) AND game_uid IS NOT NULL AND world_id IS NOT NULL;

  -- 2) room + series + members + series_players
  -- v1 room contract: room_mode must remain unclassified/null for legacy; guard sets COMPETITIVE when best_of is set.
  INSERT INTO public.rooms (id, host_user_id, invite_code, status, room_name, best_of, visibility, play_style, allocation_mode, room_mode)
  VALUES (v_room, v_host, 'huy65-test-seed-rollback-0001', 'open', 'HUY65 seed test', 3, 'private', 'fun', 'random', NULL);

  INSERT INTO public.room_series (id, room_id, round_no, best_of, rules_version)
  VALUES (v_series, v_room, 1, 3, 1);

  FOR i IN 1..10 LOOP
    INSERT INTO public.room_members (id, room_id, user_id, member_kind, display_name, status)
    VALUES (v_member_ids[i], v_room, v_users[i], 'account', 'P' || i::text, 'active');
  END LOOP;

  FOR i IN 1..10 LOOP
    INSERT INTO public.series_players (series_id, member_id, display_name, slot, team)
    VALUES (
      v_series,
      v_member_ids[i],
      'P' || i::text,
      i,
      CASE WHEN i <= 5 THEN 'a' ELSE 'b' END
    );
  END LOOP;

  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('seed_room_series_members', true, jsonb_build_object('room_id', v_room, 'series_id', v_series, 'members', 10));

  -- 3) create game (triggers: capture_started_game + series_games_context + game_players_uid)
  -- winner='a' set so profile_stats win_rate/results are testable (sync_game does not set winner).
  INSERT INTO public.series_games (id, series_id, game_no, started_at, winner)
  VALUES (v_game, v_series, 1, v_start, 'a');

  SELECT count(*) INTO v_player_count FROM public.game_players WHERE game_id = v_game;
  SELECT count(*) INTO v_uid_count FROM public.game_players WHERE game_id = v_game AND game_uid IS NOT NULL AND world_id IS NOT NULL;
  SELECT sync_status INTO v_ctx_status FROM public.game_context WHERE game_id = v_game;

  INSERT INTO huy65_results(step, ok, detail)
  VALUES (
    'seed_game_created',
    v_player_count = 10 AND v_uid_count = 10 AND v_ctx_status = 'pending',
    jsonb_build_object('game_id', v_game, 'players', v_player_count, 'players_with_uid', v_uid_count, 'context_status', v_ctx_status)
  );

  -- base payload: 10 players, camp1(blue)=team a, camp2(red)=team b, within 30 min
  v_payload := jsonb_build_object(
    'logic_world_id', 9999,
    'matches', jsonb_build_array(
      jsonb_build_object(
        'match_id', 'HUY65-MATCH-A',
        'game_type', 6,
        'game_type_name', 'Đấu Tùy Chọn 5v5',
        'start_time', extract(epoch from v_start + interval '2 minutes')::bigint,
        'duration_sec', 900,
        'win_camp', 1,
        'is_bot_match', false,
        'is_ai_mode', false,
        'is_warm_battle', false,
        'player_count', 10,
        'team_blue', jsonb_build_array(
          jsonb_build_object('uid','123456','world_id',1011,'name','P1','camp',1,'win',true,'hero_id',101,'lane',1,'kill',3,'death',1,'assist',5,'gold',12000,'damage_to_hero',50000,'damage_taken_from_hero',20000,'damage_to_turret',8000,'mvp_score',9.5,'is_mvp',true),
          jsonb_build_object('uid','123456789087647456745','world_id',1011,'name','P2','camp',1,'win',true,'hero_id',102,'lane',2,'kill',2,'death',2,'assist',6,'gold',11000,'damage_to_hero',45000,'damage_taken_from_hero',18000,'damage_to_turret',7000,'mvp_score',8.0,'is_mvp',false),
          jsonb_build_object('uid','9000000001','world_id',9999,'name','P3','camp',1,'win',true,'hero_id',103,'lane',3,'kill',5,'death',0,'assist',4,'gold',13000,'damage_to_hero',60000,'damage_taken_from_hero',15000,'damage_to_turret',9000,'mvp_score',9.0,'is_mvp',false),
          jsonb_build_object('uid','9000000002','world_id',9999,'name','P4','camp',1,'win',true,'hero_id',104,'lane',4,'kill',1,'death',3,'assist',10,'gold',9000,'damage_to_hero',20000,'damage_taken_from_hero',25000,'damage_to_turret',3000,'mvp_score',7.0,'is_mvp',false),
          jsonb_build_object('uid','9000000003','world_id',9999,'name','P5','camp',1,'win',true,'hero_id',105,'lane',5,'kill',4,'death',2,'assist',8,'gold',10000,'damage_to_hero',30000,'damage_taken_from_hero',22000,'damage_to_turret',5000,'mvp_score',8.5,'is_mvp',false)
        ),
        'team_red', jsonb_build_array(
          jsonb_build_object('uid','9000000004','world_id',9999,'name','P6','camp',2,'win',false,'hero_id',106,'lane',1,'kill',2,'death',3,'assist',2,'gold',9000,'damage_to_hero',30000,'damage_taken_from_hero',30000,'damage_to_turret',4000,'mvp_score',5.0,'is_mvp',false),
          jsonb_build_object('uid','9000000005','world_id',9999,'name','P7','camp',2,'win',false,'hero_id',107,'lane',2,'kill',1,'death',4,'assist',3,'gold',8500,'damage_to_hero',25000,'damage_taken_from_hero',32000,'damage_to_turret',2000,'mvp_score',4.5,'is_mvp',false),
          jsonb_build_object('uid','9000000006','world_id',9999,'name','P8','camp',2,'win',false,'hero_id',108,'lane',3,'kill',3,'death',2,'assist',1,'gold',9500,'damage_to_hero',35000,'damage_taken_from_hero',28000,'damage_to_turret',3000,'mvp_score',6.0,'is_mvp',false),
          jsonb_build_object('uid','9000000007','world_id',9999,'name','P9','camp',2,'win',false,'hero_id',109,'lane',4,'kill',0,'death',5,'assist',6,'gold',7000,'damage_to_hero',10000,'damage_taken_from_hero',35000,'damage_to_turret',1000,'mvp_score',3.5,'is_mvp',false),
          jsonb_build_object('uid','9000000008','world_id',9999,'name','P10','camp',2,'win',false,'hero_id',110,'lane',5,'kill',2,'death',1,'assist',2,'gold',8000,'damage_to_hero',20000,'damage_taken_from_hero',26000,'damage_to_turret',2000,'mvp_score',5.5,'is_mvp',false)
        )
      )
    )
  );

  -- (b1) outside ±30 minutes -> should not match
  v_payload_outside := jsonb_set(v_payload, '{matches,0,start_time}', to_jsonb(extract(epoch from v_start - interval '2 hours')::bigint));
  v_payload_outside := jsonb_set(v_payload_outside, '{matches,0,match_id}', '"HUY65-MATCH-OUTSIDE"');
  v_status := public.sync_game(v_game, v_payload_outside);
  SELECT sync_status, uid_hits INTO v_ctx_status, v_ctx_hits FROM public.game_context WHERE game_id = v_game;
  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('b1_outside_30min_not_matched', v_status = 'not_found' AND v_ctx_status = 'not_found',
    jsonb_build_object('status', v_status, 'context_status', v_ctx_status, 'uid_hits', v_ctx_hits));

  -- reset context for next case
  UPDATE public.game_context SET sync_status='pending', uid_hits=NULL, attempts=0, checked_at=NULL, last_error=NULL WHERE game_id=v_game;

  -- (b2) wrong game_type != 6 -> should not match/import
  v_payload_wrong_type := jsonb_set(v_payload, '{matches,0,game_type}', '5');
  v_payload_wrong_type := jsonb_set(v_payload_wrong_type, '{matches,0,match_id}', '"HUY65-MATCH-WRONGTYPE"');
  v_status := public.sync_game(v_game, v_payload_wrong_type);
  SELECT count(*) INTO v_game_match_count FROM public.game_matches WHERE match_id='HUY65-MATCH-WRONGTYPE';
  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('b2_wrong_game_type_not_matched', v_status = 'not_found' AND v_game_match_count = 0,
    jsonb_build_object('status', v_status, 'wrong_type_match_imported', v_game_match_count));

  UPDATE public.game_context SET sync_status='pending', uid_hits=NULL, attempts=0, checked_at=NULL, last_error=NULL WHERE game_id=v_game;

  -- (c1) not enough matching people (only 2 hits) -> not_found
  v_payload_low_hits := v_payload;
  v_payload_low_hits := jsonb_set(v_payload_low_hits, '{matches,0,match_id}', '"HUY65-MATCH-LOWHITS"');
  -- replace blue team with non-matching uids except keep 2
  v_payload_low_hits := jsonb_set(v_payload_low_hits, '{matches,0,team_blue}', jsonb_build_array(
    jsonb_build_object('uid','123456','world_id',1011,'name','P1','camp',1,'win',true,'hero_id',101,'lane',1,'kill',3,'death',1,'assist',5,'gold',12000,'damage_to_hero',50000,'damage_taken_from_hero',20000,'damage_to_turret',8000,'mvp_score',9.5),
    jsonb_build_object('uid','9999999991','world_id',9999,'name','X2','camp',1,'win',true,'hero_id',102,'lane',2,'kill',2,'death',2,'assist',6,'gold',11000,'damage_to_hero',45000,'damage_taken_from_hero',18000,'damage_to_turret',7000,'mvp_score',8.0),
    jsonb_build_object('uid','9999999992','world_id',9999,'name','X3','camp',1,'win',true,'hero_id',103,'lane',3,'kill',5,'death',0,'assist',4,'gold',13000,'damage_to_hero',60000,'damage_taken_from_hero',15000,'damage_to_turret',9000,'mvp_score',9.0),
    jsonb_build_object('uid','9999999993','world_id',9999,'name','X4','camp',1,'win',true,'hero_id',104,'lane',4,'kill',1,'death',3,'assist',10,'gold',9000,'damage_to_hero',20000,'damage_taken_from_hero',25000,'damage_to_turret',3000,'mvp_score',7.0),
    jsonb_build_object('uid','9999999994','world_id',9999,'name','X5','camp',1,'win',true,'hero_id',105,'lane',5,'kill',4,'death',2,'assist',8,'gold',10000,'damage_to_hero',30000,'damage_taken_from_hero',22000,'damage_to_turret',5000,'mvp_score',8.5)
  ));
  v_payload_low_hits := jsonb_set(v_payload_low_hits, '{matches,0,team_red}', jsonb_build_array(
    jsonb_build_object('uid','123456789087647456745','world_id',1011,'name','P2','camp',2,'win',false,'hero_id',106,'lane',1,'kill',2,'death',3,'assist',2,'gold',9000,'damage_to_hero',30000,'damage_taken_from_hero',30000,'damage_to_turret',4000,'mvp_score',5.0),
    jsonb_build_object('uid','9999999995','world_id',9999,'name','X6','camp',2,'win',false,'hero_id',107,'lane',2,'kill',1,'death',4,'assist',3,'gold',8500,'damage_to_hero',25000,'damage_taken_from_hero',32000,'damage_to_turret',2000,'mvp_score',4.5),
    jsonb_build_object('uid','9999999996','world_id',9999,'name','X7','camp',2,'win',false,'hero_id',108,'lane',3,'kill',3,'death',2,'assist',1,'gold',9500,'damage_to_hero',35000,'damage_taken_from_hero',28000,'damage_to_turret',3000,'mvp_score',6.0),
    jsonb_build_object('uid','9999999997','world_id',9999,'name','X8','camp',2,'win',false,'hero_id',109,'lane',4,'kill',0,'death',5,'assist',6,'gold',7000,'damage_to_hero',10000,'damage_taken_from_hero',35000,'damage_to_turret',1000,'mvp_score',3.5),
    jsonb_build_object('uid','9999999998','world_id',9999,'name','X9','camp',2,'win',false,'hero_id',110,'lane',5,'kill',2,'death',1,'assist',2,'gold',8000,'damage_to_hero',20000,'damage_taken_from_hero',26000,'damage_to_turret',2000,'mvp_score',5.5)
  ));
  v_status := public.sync_game(v_game, v_payload_low_hits);
  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('c1_low_hits_not_matched', v_status = 'not_found', jsonb_build_object('status', v_status));

  UPDATE public.game_context SET sync_status='pending', uid_hits=NULL, attempts=0, checked_at=NULL, last_error=NULL WHERE game_id=v_game;

  -- (c2) bot match -> not matched
  v_payload_bot := jsonb_set(v_payload, '{matches,0,is_bot_match}', 'true');
  v_payload_bot := jsonb_set(v_payload_bot, '{matches,0,match_id}', '"HUY65-MATCH-BOT"');
  v_status := public.sync_game(v_game, v_payload_bot);
  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('c2_bot_not_matched', v_status = 'not_found', jsonb_build_object('status', v_status));

  UPDATE public.game_context SET sync_status='pending', uid_hits=NULL, attempts=0, checked_at=NULL, last_error=NULL WHERE game_id=v_game;

  -- (a) import_matches + sync_game correct match within ±30 min => matched
  PERFORM public.import_matches(v_payload);
  SELECT count(*) INTO v_game_match_count FROM public.game_matches WHERE match_id='HUY65-MATCH-A';
  v_status := public.sync_game(v_game, v_payload);
  SELECT sync_status, uid_hits INTO v_ctx_status, v_ctx_hits FROM public.game_context WHERE game_id=v_game;
  SELECT count(*) INTO v_link_count FROM public.game_match_links WHERE game_id=v_game;
  INSERT INTO huy65_results(step, ok, detail)
  VALUES (
    'a_import_and_sync_matched',
    v_status = 'matched' AND v_ctx_status = 'matched' AND v_link_count = 1 AND v_game_match_count = 1,
    jsonb_build_object('status', v_status, 'context_status', v_ctx_status, 'uid_hits', v_ctx_hits, 'link_count', v_link_count, 'imported_match_rows', v_game_match_count)
  );

  -- (d) rerun should not create duplicate link / should remain matched
  v_status := public.sync_game(v_game, v_payload);
  SELECT count(*) INTO v_link_count FROM public.game_match_links WHERE game_id=v_game;
  INSERT INTO huy65_results(step, ok, detail)
  VALUES ('d_rerun_no_duplicate', v_status = 'matched' AND v_link_count = 1,
    jsonb_build_object('status', v_status, 'link_count', v_link_count));

  -- (e) v_player_games and profile_stats
  INSERT INTO huy65_results(step, ok, detail)
  SELECT 'e_v_player_games',
    count(*) = 10
    AND count(*) FILTER (WHERE match_id='HUY65-MATCH-A') = 10
    AND count(*) FILTER (WHERE won IS TRUE) = 5
    AND count(*) FILTER (WHERE won IS FALSE) = 5,
    jsonb_build_object(
      'rows', count(*),
      'matched_rows', count(*) FILTER (WHERE match_id='HUY65-MATCH-A'),
      'won_true', count(*) FILTER (WHERE won IS TRUE),
      'won_false', count(*) FILTER (WHERE won IS FALSE),
      'conflicts', count(*) FILTER (WHERE result_conflict IS TRUE)
    )
  FROM public.v_player_games WHERE game_id = v_game;

  INSERT INTO huy65_results(step, ok, detail)
  SELECT 'e_profile_stats_p1',
    (s->>'games')::int = 1
    AND (s->>'results')::int = 1
    AND (s->>'games_with_stats')::int = 1
    AND coalesce((s->'overview'->>'kills')::int, -1) = 3
    AND coalesce((s->>'win_rate')::numeric, -1) = 100.0,
    s
  FROM (
    SELECT public.profile_stats(v_users[1], ARRAY['fun'], NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL) AS s
  ) t;

END $$;

SELECT step, ok, detail FROM huy65_results ORDER BY step;
ROLLBACK;
