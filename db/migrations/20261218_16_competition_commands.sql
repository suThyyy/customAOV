begin;
do $$ begin if current_user<>'postgres' then raise exception 'Reviewed postgres operator required';end if;end $$;
-- Reviewed core inventory: read-only Supabase metadata, 2026-12-18.
-- Every signature, argument name, body, owner, language, search_path and ACL is pinned.
create function public.competition_assert_core(p_after_community_patch boolean default false) returns void
language plpgsql set search_path=pg_catalog,public as $check$
declare expected jsonb; actual jsonb; item jsonb; fn oid;
begin
 for item in select value from jsonb_array_elements($manifest$[{"signature":"abort_series_v2(uuid,bigint,uuid)","name":"abort_series_v2","args":["p_room_id","p_version","p_command_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"9b979fca710fe6ca7a968e878acb97d3"},
 {"signature":"add_room_player_v2(uuid,bigint,uuid,text)","name":"add_room_player_v2","args":["p_room_id","p_version","p_command_id","p_display_name"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"a69708c2617abb39bc6760cda9a415ba"},
 {"signature":"admin_correct_game_match_id(text,uuid,text,text,text)","name":"admin_correct_game_match_id","args":["p_case_id","p_game_id","p_expected_match_id","p_new_match_id","p_reason"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"295db5c835b11e803755fadb3ec11407"},
 {"signature":"assign_game_v2(uuid,bigint,uuid,uuid,text,jsonb)","name":"assign_game_v2","args":["p_room_id","p_version","p_command_id","p_game_id","p_mode","p_players"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"1ebd7acc5fad2f31c076ca2a7a3252ba"},
 {"signature":"assign_platform_role(uuid,text,text,text)","name":"assign_platform_role","args":["p_target","p_role","p_operator","p_reason"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"f12b060ebabfae87fec79610c2f20508"},
 {"signature":"assign_series_game(uuid,bigint,uuid,text,jsonb)","name":"assign_series_game","args":["p_room_id","p_version","p_game_id","p_mode","p_players"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"624d89aa810e55c65abf92d9d69f92cc"},
 {"signature":"can_read_game_roster(uuid)","name":"can_read_game_roster","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"a519d92f66be5115db7206cfe729d9cf"},
 {"signature":"cancel_game_v2(uuid,bigint,uuid,uuid)","name":"cancel_game_v2","args":["p_room_id","p_version","p_command_id","p_game_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"afc5d9a6945cce69eb3a7ff5ec71b53f"},
 {"signature":"capture_legacy_game_roster(uuid,text)","name":"capture_legacy_game_roster","args":["p_game_id","p_origin"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"9cf5896cd7a6c613290fdcceed167479"},
 {"signature":"capture_started_legacy_game()","name":"capture_started_legacy_game","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"7369d7bbfd3d806655ba2847d296534a"},
 {"signature":"close_open_room(uuid)","name":"close_open_room","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"3bcfe393bfdf26a64fc220176dedd93c"},
 {"signature":"close_room_v2(uuid,bigint,uuid)","name":"close_room_v2","args":["p_room_id","p_version","p_command_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"fddf9757469aaa49c24d05ec055bc761"},
 {"signature":"command_community(uuid,integer,uuid,jsonb)","name":"command_community","args":["p_community_id","p_expected_version","p_command_id","p_action"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"a0ccdf0b8dff431650ac797a96f8f2ba"},
 {"signature":"community_add_member(uuid,uuid)","name":"community_add_member","args":["p_community","p_user"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"5b5d5ac1f429b39d5ae7ad69e7baf468"},
 {"signature":"community_bool(jsonb,text)","name":"community_bool","args":["p","p_key"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"8b6e3a83ab6eba0dfdfb85d6642398f3"},
 {"signature":"community_event_input(uuid,jsonb)","name":"community_event_input","args":["p_community","p"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"9bc3cf6a26b934490090bd6e9a36c49f"},
 {"signature":"community_event_json(community_events,boolean)","name":"community_event_json","args":["e","p_rsvp"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"e4e5fa0f48a9e4771c45cfab449075c0"},
 {"signature":"community_event_status(community_events)","name":"community_event_status","args":["e"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"5a6750cd19c7b485e0eb672f9fe4cf8d"},
 {"signature":"community_finish(uuid,uuid,text,text,jsonb)","name":"community_finish","args":["p_community","p_command","p_operation","p_hash","p_result"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"1f6da895883bd03e3614f2f8bff2c3cd"},
 {"signature":"community_id(jsonb,text)","name":"community_id","args":["p","p_key"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"222698e48c514a89f1395a9199675789"},
 {"signature":"community_need(text,text)","name":"community_need","args":["p_role","p_level"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"512213e8921e912544dafc03b7a5f3b7"},
 {"signature":"community_person(uuid)","name":"community_person","args":["p_user"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"77715a4ebf96d88456d5a1d2c7810e0b"},
 {"signature":"community_remove_member(uuid,uuid)","name":"community_remove_member","args":["p_community","p_user"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"218f902961d628559bf20863ed200c0b"},
 {"signature":"community_require_uid()","name":"community_require_uid","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"d6ba85541bd53d1c94145ca28bd5d8cf"},
 {"signature":"community_role(uuid,uuid)","name":"community_role","args":["p_community","p_user"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"771b8ce5c45808bf1522e6a4a0563985"},
 {"signature":"community_settings(jsonb)","name":"community_settings","args":["p"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"33287e96cf6c98a1004bdfd50a29102c"},
 {"signature":"community_summary(communities,uuid)","name":"community_summary","args":["c","p_me"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"67b162af125dbd494c2fcd5c5fa8f8cf"},
 {"signature":"community_text(jsonb,text,integer,integer)","name":"community_text","args":["p","p_key","p_min","p_max"],"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"dfab6d9d2e6ed64abf3267bc6a875ea9"},
 {"signature":"community_uid()","name":"community_uid","args":null,"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"f135ba8c30f8f8cca4a774ecd5849733"},
 {"signature":"configure_room_v2(uuid,bigint,uuid,text,text)","name":"configure_room_v2","args":["p_room_id","p_version","p_command_id","p_style","p_mode"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"1ac8acf314f37d953c2cdb4088c3d100"},
 {"signature":"confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)","name":"confirm_game_result_v2","args":["p_room_id","p_version","p_command_id","p_game_id","p_match_id","p_winner","p_confirm"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"3edb39ecabafd33b7a643f9ac33468f5"},
 {"signature":"continue_open_room_queue(uuid)","name":"continue_open_room_queue","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"6c1c6e196797cc3d5ac325368c2a3bd8"},
 {"signature":"create_community(uuid,jsonb)","name":"create_community","args":["p_command_id","p_settings"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"16365dbfc918aece64898dc9534df463"},
 {"signature":"create_open_room()","name":"create_open_room","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"5b04817b701a76279512071c57425ec9"},
 {"signature":"create_room_v2(uuid,text,text,integer,text,text,text)","name":"create_room_v2","args":["p_command_id","p_name","p_room_mode","p_best_of","p_visibility","p_style","p_mode"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"4b3dc9cb2c96f8917955f04bfd48377f"},
 {"signature":"create_series_room(text,integer,text,text,text)","name":"create_series_room","args":["p_name","p_best_of","p_visibility","p_style","p_mode"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"0c352d9382a0f57fa884d9e8f5fd0813"},
 {"signature":"discover_rooms_v2()","name":"discover_rooms_v2","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"fd94c2ae787d6baf854ddc92bd8079d5"},
 {"signature":"discover_series_rooms()","name":"discover_series_rooms","args":["room_id","room_name","best_of","play_style","allocation_mode","invite_code"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"cfc71bef6278a6b88f486f74e2ef6902"},
 {"signature":"end_open_room_round(uuid)","name":"end_open_room_round","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"5063c01e6304bc4c7e349bd9df9b65e5"},
 {"signature":"fill_preparation_slot_v2(uuid,bigint,uuid,uuid,integer,uuid)","name":"fill_preparation_slot_v2","args":["p_room_id","p_version","p_command_id","p_preparation_id","p_slot","p_member_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"825057a4a68b12a5b4e82ce8acbc66cf"},
 {"signature":"guard_finalized_game_v2()","name":"guard_finalized_game_v2","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"b1c79ec4660794a48e8741a95d25334b"},
 {"signature":"guard_game_player_snapshot()","name":"guard_game_player_snapshot","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"f210e43a6f083f39982294404ed65115"},
 {"signature":"guard_game_roster_header()","name":"guard_game_roster_header","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"50836eb8b5340b6d512b8a3d968512d8"},
 {"signature":"guard_preparation_room_links()","name":"guard_preparation_room_links","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"8fb60ebb417ebef0d78ff0292b87b2d6"},
 {"signature":"guard_queue_capacity()","name":"guard_queue_capacity","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"a6e1264ab70e000cdd8b6fb7348294e4"},
 {"signature":"guard_room_modes_foundation()","name":"guard_room_modes_foundation","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"dc030ee524b8b26703efb5fad3a71ec7"},
 {"signature":"guard_series_rules_foundation()","name":"guard_series_rules_foundation","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"edd1a3335212d600702f35255f7c4552"},
 {"signature":"handle_anonymous_user_upgrade()","name":"handle_anonymous_user_upgrade","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"be6026d634710e24280681b43493f482"},
 {"signature":"handle_new_user()","name":"handle_new_user","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}","hash":"64956f1ce83f1c4a09e2005bc3f572de"},
 {"signature":"host_add_player_to_room(uuid,text)","name":"host_add_player_to_room","args":["p_room_id","p_display_name"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"0850d6ac30d006e6caf9ce53ae1da3d0"},
 {"signature":"host_kick_room_member(uuid,uuid)","name":"host_kick_room_member","args":["p_room_id","p_member_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"f0f44ae38d1b906695966ff4617ea017"},
 {"signature":"host_requeue_room_member(uuid,uuid)","name":"host_requeue_room_member","args":["p_room_id","p_member_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"68dda770566ae64df45ce16720265daf"},
 {"signature":"huy11_lock_preparing(uuid,bigint)","name":"huy11_lock_preparing","args":["p_room_id","p_version"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"41c8f21ae8aa4ca467692ab6a5cf04f2"},
 {"signature":"huy9_can_access_room(uuid)","name":"huy9_can_access_room","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public","row_security=off"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"aa9548f60d2c6e02208999cc0a4241af"},
 {"signature":"huy9_ensure_user_profiles(uuid,jsonb,text)","name":"huy9_ensure_user_profiles","args":["p_user_id","p_metadata","p_email"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"a624c2a2462414da269b1032128a9fdf"},
 {"signature":"huy9_is_anonymous_session()","name":"huy9_is_anonymous_session","args":null,"owner":"postgres","definer":false,"lang":"sql","config":["search_path=pg_catalog"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"b72bd25e3b0987d54dee2d35c1f3a5e7"},
 {"signature":"join_open_room(text,text)","name":"join_open_room","args":["p_invite_code","p_display_name"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"b0912b4fe602ce37395e22ae3862a3b7"},
 {"signature":"kick_room_member_v2(uuid,bigint,uuid,uuid)","name":"kick_room_member_v2","args":["p_room_id","p_version","p_command_id","p_member_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"d5918db378d014277ddfcda8d76f930d"},
 {"signature":"leave_open_room(uuid)","name":"leave_open_room","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"57cc8860fb3570cb13568e746fe4c389"},
 {"signature":"list_communities()","name":"list_communities","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres,anon=X/postgres}","hash":"8956cf6b3f0029ea951e9905f48f9a67"},
 {"signature":"open_event_room(uuid,uuid)","name":"open_event_room","args":["p_event_id","p_command_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"be565f688b505b7ef74611d5981d2e65"},
 {"signature":"phase3_internal_continue(uuid)","name":"phase3_internal_continue","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"86d637e805b67df7141e3b719878d440"},
 {"signature":"phase3_internal_end_open_room_round(uuid)","name":"phase3_internal_end_open_room_round","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"18c368c3eb0d22473bba49d5bd5a70e7"},
 {"signature":"phase3_internal_kick(uuid,uuid)","name":"phase3_internal_kick","args":["p_room_id","p_member_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"26c4b493964e317d1ddf7218b8c77045"},
 {"signature":"phase3_internal_start_open_room_round(uuid)","name":"phase3_internal_start_open_room_round","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"5570800612edab74dce0d93ae8ce6534"},
 {"signature":"prepare_game_v2(uuid,bigint,uuid)","name":"prepare_game_v2","args":["p_room_id","p_version","p_command_id"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"a44b6e3c2a1e160a47436205ee74d84d"},
 {"signature":"prepare_next_open_room_round(uuid)","name":"prepare_next_open_room_round","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"a6d14bac6fc8e028f689ac0e7dab0d43"},
 {"signature":"prepare_next_series_v2(uuid,bigint,uuid,boolean)","name":"prepare_next_series_v2","args":["p_room_id","p_version","p_command_id","p_keep_players"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"22e31835d9dc221cc6c039cf3bb284c6"},
 {"signature":"prevent_active_series_close()","name":"prevent_active_series_close","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"b4db4b5ebe41091815cf3581e7837a10"},
 {"signature":"prevent_profile_role_escalation()","name":"prevent_profile_role_escalation","args":null,"owner":"postgres","definer":false,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}","hash":"afd1532b7ef7f75c7b016308f89b7936"},
 {"signature":"queue_changed()","name":"queue_changed","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres}","hash":"188be852b704f4a2d6befd85afc8595d"},
 {"signature":"read_community(uuid)","name":"read_community","args":["p_community_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres,anon=X/postgres}","hash":"2b694e80a93f956bc2cceda105779d00"},
 {"signature":"read_game_detail_v2(uuid)","name":"read_game_detail_v2","args":["p_game_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"848ce990076a37351db1190032b553f1"},
 {"signature":"read_game_lobby_code_v2(uuid)","name":"read_game_lobby_code_v2","args":["p_game_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"f8b24adafcb6fbdbc537c63373c839a7"},
 {"signature":"read_game_roster(uuid)","name":"read_game_roster","args":["p_game_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"58d5dfc477d9d9e2aca373285838f2a0"},
 {"signature":"read_my_platform_role()","name":"read_my_platform_role","args":null,"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"521c8fb78fce2972bb09dc3dd4f17d18"},
 {"signature":"read_open_room_state(uuid)","name":"read_open_room_state","args":["p_room_id"],"owner":"postgres","definer":false,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"a9b846cd405d8af00dc16238bc2e73e4"},
 {"signature":"read_public_game_results(uuid)","name":"read_public_game_results","args":["p_room_id","series_id","game_no","match_id","winner","ended_at","provenance","verification"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"726d5cb6952aafa1dae0db2b214c4993"},
 {"signature":"read_room_capabilities(uuid)","name":"read_room_capabilities","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"567b70e235d7384079cac164fe3b776b"},
 {"signature":"read_room_history_v2(uuid,integer,integer,integer)","name":"read_room_history_v2","args":["p_room_id","p_limit","p_before_round","p_before_game"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"d9737e85cff424573c7fd822f06c4a2f"},
 {"signature":"read_room_invite_preview_v2(text)","name":"read_room_invite_preview_v2","args":["p_invite_code"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"cff7259ff2bb65f22c217c5469ace6ed"},
 {"signature":"read_room_state_v2(uuid)","name":"read_room_state_v2","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"9683850f77050c9a06376bc4386ff4f9"},
 {"signature":"replace_open_room_player(uuid,bigint,uuid)","name":"replace_open_room_player","args":["p_room_id","p_version","p_member_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"a08d200c3cf63b75fff08cef8dd4194a"},
 {"signature":"report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)","name":"report_series_result","args":["p_room_id","p_version","p_game_id","p_match_id","p_winner","p_confirm","p_correct"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"c51f549087b5caf1591103ed7489d32e"},
 {"signature":"request_game_uid_change(text)","name":"request_game_uid_change","args":["new_game_uid"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"07baa841b4394d6ccd88ba3ccc22266c"},
 {"signature":"requeue_room_member_v2(uuid,bigint,uuid,uuid)","name":"requeue_room_member_v2","args":["p_room_id","p_version","p_command_id","p_member_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"d89f0a478db6ee209250b409daeef589"},
 {"signature":"require_room_organizer(uuid)","name":"require_room_organizer","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"0f75b02e2066d89f384ee998197a0511"},
 {"signature":"rls_auto_enable()","name":"rls_auto_enable","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog"],"acl":"{=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}","hash":"7b5439f58ca9bda54c3dbea76f2d258d"},
 {"signature":"room_modes_membership_changed()","name":"room_modes_membership_changed","args":null,"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"79edd5e60c3e08b7fceb7bd3ea9c9ee5"},
 {"signature":"room_modes_require_legacy(uuid)","name":"room_modes_require_legacy","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"0765d4bd0b3a90d49a361b5e3ce04637"},
 {"signature":"room_v2_finish(uuid,uuid,text,jsonb,jsonb)","name":"room_v2_finish","args":["p_room","p_command","p_operation","p_payload","p_reference"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres}","hash":"15b14fc7e05e6350a4ffac2fb15a647d"},
 {"signature":"room_v2_lock(uuid,bigint)","name":"room_v2_lock","args":["p_room","p_version"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"e90eb3bfc3b5e8882bc352454698570f"},
 {"signature":"room_v2_prepare(uuid,boolean,uuid)","name":"room_v2_prepare","args":["p_room","p_keep","p_series"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"ff1d317ac1c90527452bc348b6e0b6c7"},
 {"signature":"room_v2_queue_command(uuid,bigint,uuid,text,jsonb)","name":"room_v2_queue_command","args":["p_room","p_version","p_command","p_action","p_payload"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"9086658064f0b3d7eee5a862b5a833a4"},
 {"signature":"room_v2_receipt(uuid,uuid,text,jsonb)","name":"room_v2_receipt","args":["p_room","p_command","p_operation","p_payload"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public, extensions"],"acl":"{postgres=X/postgres}","hash":"2e6872c81c0bc4928b628f22ef38c5b7"},
 {"signature":"rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)","name":"rotate_normal_match_v2","args":["p_room_id","p_version","p_command_id","p_completed_game_id","p_action"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"11276991f33ed28d9fccc06f04252569"},
 {"signature":"save_open_room_lineup(uuid,bigint,jsonb)","name":"save_open_room_lineup","args":["p_room_id","p_version","p_players"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"d5859822418393a9764c44328f51c6af"},
 {"signature":"save_preparation_lineup_v2(uuid,bigint,uuid,uuid,jsonb)","name":"save_preparation_lineup_v2","args":["p_room_id","p_version","p_command_id","p_preparation_id","p_players"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"b735598a90e5151615254287021138e0"},
 {"signature":"search_invitable_users(uuid,text)","name":"search_invitable_users","args":["p_community_id","p_query"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"8e4900be0660e9c00c2d32577d23ae46"},
 {"signature":"series_host(uuid,bigint)","name":"series_host","args":["p_room_id","p_version"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"7c84e6c66f97a726b7a34fc85da6ceb5"},
 {"signature":"set_game_lobby_code_v2(uuid,bigint,uuid,uuid,text)","name":"set_game_lobby_code_v2","args":["p_room_id","p_version","p_command_id","p_game_id","p_code"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"c2b83d49d82102c00a7a01bfef17e45d"},
 {"signature":"set_profile_role(uuid,text)","name":"set_profile_role","args":["target_user_id","target_role"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres}","hash":"49e90c9dbf5521f13caf97b74159d3a5"},
 {"signature":"set_room_allocation_mode(uuid,bigint,text)","name":"set_room_allocation_mode","args":["p_room_id","p_version","p_mode"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"9629345307798fd6b7791f6c42e2fa7e"},
 {"signature":"set_room_format_v2(uuid,bigint,uuid,text,integer)","name":"set_room_format_v2","args":["p_room_id","p_version","p_command_id","p_room_mode","p_best_of"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"6168a36041a2f972e3f081c364db0f8e"},
 {"signature":"set_room_play_style(uuid,bigint,text)","name":"set_room_play_style","args":["p_room_id","p_version","p_style"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"033a521d1f2a5ee54f8eb6ef8ce255ec"},
 {"signature":"set_room_visibility_v2(uuid,bigint,uuid,text)","name":"set_room_visibility_v2","args":["p_room_id","p_version","p_command_id","p_visibility"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"26cb0937c719bd3f05087e9176783c75"},
 {"signature":"start_game_v2(uuid,bigint,uuid,uuid)","name":"start_game_v2","args":["p_room_id","p_version","p_command_id","p_preparation_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"43e0011c78148354d34674f131a55f14"},
 {"signature":"start_open_room_round(uuid)","name":"start_open_room_round","args":["p_room_id"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"a0f7eed903b793d2acb0c5e56ae8df1a"},
 {"signature":"start_series_game(uuid,bigint)","name":"start_series_game","args":["p_room_id","p_version"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"1f207ee71291a8c13580ba0664a1ab96"},
 {"signature":"swap_open_room_players(uuid,bigint,uuid,uuid)","name":"swap_open_room_players","args":["p_room_id","p_version","p_first","p_second"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}","hash":"9bb6349a2451d7ced3d80b442c03d05a"},
 {"signature":"swap_preparation_players_v2(uuid,bigint,uuid,uuid,uuid,uuid)","name":"swap_preparation_players_v2","args":["p_room_id","p_version","p_command_id","p_preparation_id","p_first","p_second"],"owner":"postgres","definer":true,"lang":"sql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"baad525931c0d627c72cbc67784a06c9"},
 {"signature":"upgrade_series_best_of_v2(uuid,bigint,uuid,integer)","name":"upgrade_series_best_of_v2","args":["p_room_id","p_version","p_command_id","p_best_of"],"owner":"postgres","definer":true,"lang":"plpgsql","config":["search_path=pg_catalog, public"],"acl":"{postgres=X/postgres,authenticated=X/postgres}","hash":"33c0e856c08fde0aa058bd55ae0b433c"}]$manifest$::jsonb) loop
  fn:=to_regprocedure('public.'||(item->>'signature'));
  if fn is null then raise exception 'CORE_MISSING: %',item->>'signature';end if;
  select jsonb_build_object('signature',p.oid::regprocedure::text,'name',p.proname,
   'args',p.proargnames,'owner',pg_get_userbyid(p.proowner),'definer',p.prosecdef,
   'lang',l.lanname,'config',p.proconfig,'acl',p.proacl::text,
   'hash',md5(btrim(replace(case when p_after_community_patch and p.proname='command_community'
    then replace(p.prosrc,E'\n perform public.competition_lock();','') else p.prosrc end,E'\r\n',E'\n'),E' \t\r\n'))) into actual
   from pg_proc p join pg_language l on l.oid=p.prolang where p.oid=fn;
  if actual is distinct from item then raise exception 'CORE_CONTRACT_DRIFT: %',item->>'signature';end if;
  if p_after_community_patch and item->>'name'='command_community' and
   position('perform public.competition_lock();' in (select prosrc from pg_proc where oid=fn))=0
  then raise exception 'COMMUNITY_LOCK_PATCH_MISSING';end if;
  if (select count(*) from pg_proc where pronamespace='public'::regnamespace and proname=item->>'name')<>1
   then raise exception 'CORE_UNEXPECTED_OVERLOAD: %',item->>'name';end if;
 end loop;
end $check$;
revoke all on function public.competition_assert_core(boolean) from public,anon,authenticated,service_role;
select public.competition_assert_core();

-- Source-only insertion: reviewed hashes above prove the first BEGIN is the entry.
-- Metadata/ACL must remain unchanged, and exactly one insertion must occur.
create function public.competition_patch_core(p_signature text,p_guard text) returns void
language plpgsql set search_path=pg_catalog,public as $patch$
declare fn oid; src text; patched text; definition text; before_meta jsonb; after_meta jsonb;
begin
 fn:=to_regprocedure('public.'||p_signature);
 if fn is null then raise exception 'CORE_MISSING: %',p_signature;end if;
 select prosrc,to_jsonb(p)-'prosrc' into src,before_meta from pg_proc p where oid=fn;
 if position(p_guard in src)>0 then raise exception 'CORE_ALREADY_PATCHED: %',p_signature;end if;
 patched:=regexp_replace(src,'\mbegin\M',E'begin\n'||p_guard,'i');
 if patched=src or length(patched)-length(replace(patched,p_guard,''))<>length(p_guard)
 then raise exception 'CORE_PATCH_FAILED: %',p_signature;end if;
 definition:=pg_get_functiondef(fn);
 if position(src in definition)=0 then raise exception 'CORE_SOURCE_NOT_FOUND';end if;
 definition:=overlay(definition placing patched from position(src in definition) for length(src));
 execute definition;
 select to_jsonb(p)-'prosrc' into after_meta from pg_proc p where oid=fn;
 if before_meta is distinct from after_meta then raise exception 'CORE_METADATA_CHANGED: %',p_signature;end if;
end $patch$;
revoke all on function public.competition_patch_core(text,text) from public,anon,authenticated,service_role;
create function public.competition_btc(p_id uuid) returns public.competition_tournaments
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments; me uuid:=public.community_require_uid();
begin
 select * into t from public.competition_tournaments where id=p_id for update;
 if not found then raise exception 'NOT_FOUND';end if;
 if t.btc_id<>me then raise exception 'NOT_BTC';end if;
 return t;
end $$;

-- A single command envelope provides actor-scoped payload-checked retry semantics.
create function public.command_competition(p_command_id uuid,p_action jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.community_require_uid(); op text:=p_action->>'type';
 old public.competition_receipts; team public.competition_teams; req public.competition_team_requests;
 tour public.competition_tournaments; reg public.competition_registrations;
 cid uuid; target uuid; tid uuid; rid uuid; result jsonb:='{}'; token text; role_name text;
 slot text; other_slot text; value jsonb; v_graph jsonb; row_node jsonb; cnt integer; version_no bigint;
 nodes jsonb; src jsonb; sources jsonb; prefix text;
begin
 perform public.competition_lock();
 if p_command_id is null or jsonb_typeof(p_action) is distinct from 'object' or op is null then raise exception 'INVALID_INPUT';end if;
 select * into old from public.competition_receipts where actor_id=me and command_id=p_command_id;
 if found then
  if old.payload is distinct from p_action then raise exception 'COMMAND_MISMATCH';end if;
  return old.result||jsonb_build_object('replayed',true);
 end if;
 if op='request_team' then
  cid:=(p_action->>'community_id')::uuid;
  perform 1 from public.communities where id=cid and deleted_at is null for update;
  if not found or public.community_role(cid,me) is null then raise exception 'NOT_MEMBER';end if;
  if exists(select from public.competition_team_members where community_id=cid and account_id=me) then raise exception 'ALREADY_IN_TEAM';end if;
  insert into public.competition_team_requests(id,community_id,requester_id,name,logo)
   values(p_command_id,cid,me,btrim(p_action->>'name'),coalesce(p_action->>'logo',''));
  result:=jsonb_build_object('request_id',p_command_id);
 elsif op='review_team' then
  select * into req from public.competition_team_requests where id=(p_action->>'request_id')::uuid for update;
  if not found then raise exception 'NOT_FOUND';end if;
  perform 1 from public.communities where id=req.community_id and deleted_at is null for update;
  if not found then raise exception 'NOT_FOUND';end if;
  perform public.community_need(public.community_role(req.community_id,me),'manager');
  if req.status<>'pending' then raise exception 'REQUEST_FINALIZED';end if;
  if p_action->>'decision'='approve' then
   if public.community_role(req.community_id,req.requester_id) is null then raise exception 'NOT_MEMBER';end if;
   if exists(select from public.competition_team_members where community_id=req.community_id and account_id=req.requester_id) then raise exception 'ALREADY_IN_TEAM';end if;
   insert into public.competition_teams(community_id,name,logo,captain_id)
    values(req.community_id,req.name,req.logo,req.requester_id) returning id into tid;
   insert into public.competition_team_members(team_id,community_id,account_id) values(tid,req.community_id,req.requester_id);
   update public.competition_team_requests set status='approved',team_id=tid,reviewer_id=me,decided_at=statement_timestamp() where id=req.id;
  elsif p_action->>'decision'='reject' then
   update public.competition_team_requests set status='rejected',reviewer_id=me,reason=p_action->>'reason',decided_at=statement_timestamp() where id=req.id;
  else raise exception 'INVALID_DECISION';end if;
  result:=jsonb_build_object('team_id',tid,'request_id',req.id);
 elsif op in ('edit_team','add_member','kick_member','appoint_captain','dissolve_team') then
  select * into team from public.competition_teams where id=(p_action->>'team_id')::uuid and deleted_at is null for update;
  if not found then raise exception 'NOT_FOUND';end if;
  if team.captain_id<>me then raise exception 'NOT_CAPTAIN';end if;
  if (p_action->>'version')::bigint is distinct from team.version then raise exception 'STALE_VERSION' using errcode='40001';end if;
  target:=(p_action->>'account_id')::uuid;
  if op='edit_team' then
   update public.competition_teams set name=btrim(p_action->>'name'),logo=coalesce(p_action->>'logo','') where id=team.id;
  elsif op='add_member' then
   if public.community_role(team.community_id,target) is null then raise exception 'NOT_MEMBER';end if;
   if exists(select from public.competition_team_members where community_id=team.community_id and account_id=target) then
    raise exception 'ALREADY_IN_TEAM' using detail=(select team_id::text from public.competition_team_members where community_id=team.community_id and account_id=target);
   end if;
   if (select count(*) from public.competition_team_members where team_id=team.id)>=10 then raise exception 'TEAM_FULL';end if;
   insert into public.competition_team_members values(team.id,team.community_id,target,statement_timestamp());
  elsif op='kick_member' then
   if target=team.captain_id then raise exception 'CAPTAIN_HANDOVER_REQUIRED';end if;
   delete from public.competition_team_members where team_id=team.id and account_id=target;
   if not found then raise exception 'NOT_TEAM_MEMBER';end if;
  elsif op='appoint_captain' then
   if not exists(select from public.competition_team_members where team_id=team.id and account_id=target) then raise exception 'NOT_TEAM_MEMBER';end if;
   update public.competition_teams set captain_id=target where id=team.id;
  else
   if p_action->>'confirm_name' is distinct from team.name then raise exception 'CONFIRMATION_REQUIRED';end if;
   delete from public.competition_team_members where team_id=team.id;
   update public.competition_teams set deleted_at=statement_timestamp() where id=team.id;
  end if;
  update public.competition_teams set version=version+1 where id=team.id;
  result:=jsonb_build_object('team_id',team.id,'version',team.version+1);
 elsif op='create_tournament' then
  cid:=(p_action->>'community_id')::uuid;
  perform 1 from public.communities where id=cid and deleted_at is null for update;
  if not found then raise exception 'NOT_FOUND';end if;
  perform public.community_need(public.community_role(cid,me),'manager');
  insert into public.competition_tournaments(id,community_id,btc_id,name,scope,format,description,rules,banner,
    starts_at,ends_at,registration_ends_at,points_per_win)
   values(p_command_id,cid,me,btrim(p_action->>'name'),p_action->>'scope',p_action->>'format',
    coalesce(p_action->>'description',''),coalesce(p_action->>'rules',''),coalesce(p_action->>'banner',''),
    (p_action->>'starts_at')::timestamptz,(p_action->>'ends_at')::timestamptz,(p_action->>'registration_ends_at')::timestamptz,
    (p_action->>'points_per_win')::integer);
  result:=jsonb_build_object('tournament_id',p_command_id,'version',0);
 elsif op='register_team' then
  select * into tour from public.competition_tournaments where id=(p_action->>'tournament_id')::uuid for update;
  if not found or tour.state<>'REGISTRATION_OPEN' then raise exception 'REGISTRATION_CLOSED';end if;
  select * into team from public.competition_teams where id=(p_action->>'team_id')::uuid and deleted_at is null;
  if not found or team.captain_id<>me then raise exception 'NOT_CAPTAIN';end if;
  if tour.scope='INTERNAL' and team.community_id<>tour.community_id then raise exception 'SCOPE_DENIED';end if;
  if tour.scope='INVITATION' and ((p_action->>'confirm')::boolean is distinct from true
    or tour.invite_hash is null or encode(extensions.digest(coalesce(p_action->>'token',''),'sha256'),'hex')<>tour.invite_hash)
  then raise exception 'INVITATION_REQUIRED';end if;
  insert into public.competition_registrations(tournament_id,team_id,team_name,team_logo,submitted_by)
   values(tour.id,team.id,team.name,team.logo,me) returning id into rid;
  result:=jsonb_build_object('registration_id',rid);
 else
  tour:=public.competition_btc((p_action->>'tournament_id')::uuid);
  if (p_action->>'version')::bigint is distinct from tour.version then raise exception 'STALE_VERSION' using errcode='40001';end if;
  if tour.state='COMPLETED' then raise exception 'TOURNAMENT_FINALIZED';end if;
  if op='edit_tournament' then
   if tour.locked_at is not null then raise exception 'GRAPH_LOCKED';end if;
   if tour.scope is distinct from p_action->>'scope' and exists(select from public.competition_registrations where tournament_id=tour.id)
   then raise exception 'REGISTRATION_SCOPE_IN_USE';end if;
   if tour.graph is not null and (tour.format is distinct from p_action->>'format'
    or tour.points_per_win is distinct from (p_action->>'points_per_win')::integer) then
    update public.rooms set status='closed',closed_at=statement_timestamp(),phase_v2='CLOSED' where competition_tournament_id=tour.id;
    update public.competition_tournaments set graph=null,placements='{}',state='REGISTRATION_CLOSED' where id=tour.id;
    perform public.competition_rebuild_resolution(tour.id);
   end if;
   update public.competition_tournaments set name=btrim(p_action->>'name'),description=coalesce(p_action->>'description',''),
    rules=coalesce(p_action->>'rules',''),banner=coalesce(p_action->>'banner',''),
    starts_at=(p_action->>'starts_at')::timestamptz,ends_at=(p_action->>'ends_at')::timestamptz,
    registration_ends_at=(p_action->>'registration_ends_at')::timestamptz,
    format=p_action->>'format',scope=p_action->>'scope',points_per_win=(p_action->>'points_per_win')::integer where id=tour.id;
  elsif op in ('publish','open_registration','close_registration') then
   if tour.graph is not null or tour.locked_at is not null then raise exception 'GRAPH_EXISTS';end if;
   if op='publish' and tour.state<>'DRAFT' then raise exception 'INVALID_STATE';end if;
   if op='close_registration' and tour.state<>'REGISTRATION_OPEN' then raise exception 'INVALID_STATE';end if;
   update public.competition_tournaments set state=case when op='close_registration' then 'REGISTRATION_CLOSED' else 'REGISTRATION_OPEN' end where id=tour.id;
  elsif op='issue_invitation' then
   if tour.scope<>'INVITATION' then raise exception 'INVALID_SCOPE';end if;
   token:=encode(extensions.gen_random_bytes(32),'hex');
   update public.competition_tournaments set invite_hash=encode(extensions.digest(token,'sha256'),'hex') where id=tour.id;
   result:=jsonb_build_object('token',token);
  elsif op='review_registration' then
   if tour.graph is not null or tour.state not in ('REGISTRATION_OPEN','REGISTRATION_CLOSED') then raise exception 'INVALID_STATE';end if;
   select * into reg from public.competition_registrations where id=(p_action->>'registration_id')::uuid and tournament_id=tour.id for update;
   if not found or reg.status<>'pending' then raise exception 'REGISTRATION_FINALIZED';end if;
   if coalesce(p_action->>'decision','') not in ('approve','reject') then raise exception 'INVALID_DECISION';end if;
   if not exists(select from public.competition_teams where id=reg.team_id and deleted_at is null) then raise exception 'TEAM_DISSOLVED';end if;
   update public.competition_registrations set status=case when p_action->>'decision'='approve' then 'approved' else 'rejected' end,
    reviewer_id=me,reason=p_action->>'reason' where id=reg.id;
  elsif op='generate' then
   if tour.locked_at is not null or tour.state not in ('REGISTRATION_CLOSED','READY') then raise exception 'GRAPH_LOCKED_OR_INVALID_STATE';end if;
   select count(*) into cnt from public.competition_registrations where tournament_id=tour.id and status='approved';
   if tour.format='GROUP_KNOCKOUT' and tour.points_per_win is null then raise exception 'POINTS_REQUIRED';end if;
   v_graph:=public.competition_graph(tour.format,cnt);
   prefix:=format('v%s:',tour.graph_version+1);nodes:='[]';
   for row_node in select * from jsonb_array_elements(v_graph->'nodes') loop
    sources:='[]';
    for src in select * from jsonb_array_elements(row_node->'sources') loop
     if src ? 'match' then src:=jsonb_set(src,'{match}',to_jsonb(prefix||(src->>'match')));end if;
     sources:=sources||jsonb_build_array(src);
    end loop;
    nodes:=nodes||jsonb_build_array(row_node||jsonb_build_object('id',prefix||(row_node->>'id'),'sources',sources));
   end loop;
   v_graph:=v_graph||jsonb_build_object('nodes',nodes,'final',prefix||(v_graph->>'final'));
   update public.rooms set status='closed',closed_at=statement_timestamp(),phase_v2='CLOSED'
    where competition_tournament_id=tour.id;
   delete from public.competition_tie_orders where tournament_id=tour.id;
   -- Old version and its closed Rooms remain as references; no destructive cascade.
   update public.competition_tournaments set graph=v_graph,placements='{}',graph_version=graph_version+1,state='READY' where id=tour.id;
   for row_node in select * from jsonb_array_elements(v_graph->'nodes') loop
    insert into public.competition_matches(tournament_id,node_id,graph_version) values(tour.id,row_node->>'id',tour.graph_version+1);
   end loop;
   perform public.competition_rebuild_resolution(tour.id);
  elsif op='place' then
   if tour.locked_at is not null or tour.graph is null then raise exception 'GRAPH_LOCKED_OR_MISSING';end if;
   slot:=p_action->>'slot';tid:=(p_action->>'team_id')::uuid;
   if not exists(select from jsonb_array_elements(tour.graph->'initial') s where s->>'slot'=slot) then raise exception 'INVALID_INITIAL_SLOT';end if;
   if tid is null then tour.placements:=tour.placements-slot;
   else
    if not exists(select from public.competition_registrations where tournament_id=tour.id and team_id=tid and status='approved') then raise exception 'TEAM_NOT_APPROVED';end if;
    select kv.key into other_slot from jsonb_each_text(tour.placements) kv where kv.value=tid::text;
    value:=tour.placements->slot;
    if other_slot is not null then
     tour.placements:=tour.placements-other_slot;
     if value is not null then tour.placements:=jsonb_set(tour.placements,array[other_slot],value);end if;
    end if;
    tour.placements:=jsonb_set(tour.placements,array[slot],to_jsonb(tid::text));
   end if;
   update public.competition_tournaments set placements=tour.placements where id=tour.id;
   perform public.competition_rebuild_resolution(tour.id);
  elsif op='configure_match' then
   if (p_action->>'best_of')::integer not in (1,3,5,7) then raise exception 'INVALID_BO';end if;
   update public.competition_matches set best_of=(p_action->>'best_of')::integer,scheduled_at=(p_action->>'scheduled_at')::timestamptz
    where tournament_id=tour.id and node_id=p_action->>'node_id' and graph_version=tour.graph_version and finalized_at is null
    and (best_of=(p_action->>'best_of')::integer or series_id is null
     or not exists(select from public.series_games where series_id=competition_matches.series_id));
   if not found then raise exception 'MATCH_STARTED_OR_MISSING';end if;
  else raise exception 'UNKNOWN_COMMAND';end if;
  update public.competition_tournaments set version=version+1 where id=tour.id returning version into version_no;
  result:=result||jsonb_build_object('tournament_id',tour.id,'version',version_no);
 end if;
 -- Check cross-tournament uniqueness now, not only at transaction commit.
 if exists(select r.tournament_id,m.account_id from public.competition_registrations r
  join public.competition_tournaments t on t.id=r.tournament_id join public.competition_team_members m on m.team_id=r.team_id
  where r.status='approved' and t.state<>'COMPLETED' group by r.tournament_id,m.account_id having count(*)>1)
 then raise exception 'TOURNAMENT_ACCOUNT_DUPLICATE';end if;
 insert into public.competition_receipts(actor_id,command_id,payload,result) values(me,p_command_id,p_action,result);
 return result||jsonb_build_object('replayed',false);
end $$;

-- Existing Community mutations must acquire the module lock BEFORE their row locks.
select public.competition_patch_core('command_community(uuid,integer,uuid,jsonb)',
 ' perform public.competition_lock();');
create function public.competition_community_member_delete() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.competition_lock();
 if exists(select from public.competition_teams where community_id=old.community_id and captain_id=old.user_id and deleted_at is null)
 then raise exception 'CAPTAIN_HANDOVER_REQUIRED';end if;
 update public.competition_teams set version=version+1 where id in
  (select team_id from public.competition_team_members where community_id=old.community_id and account_id=old.user_id);
 delete from public.competition_team_members where community_id=old.community_id and account_id=old.user_id;
 return old;
end $$;
create trigger competition_community_member_delete before delete on public.community_members
 for each row execute function public.competition_community_member_delete();
create function public.competition_community_delete() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.deleted_at is null and new.deleted_at is not null then
  perform public.competition_lock();
  delete from public.competition_team_members where community_id=old.id;
  update public.competition_teams set deleted_at=statement_timestamp(),version=version+1 where community_id=old.id and deleted_at is null;
  update public.competition_team_requests set status='rejected',reason='Community deleted',decided_at=statement_timestamp()
   where community_id=old.id and status='pending';
 end if;
 return new;
end $$;
create trigger competition_community_delete before update on public.communities
 for each row execute function public.competition_community_delete();
revoke all on function public.competition_btc(uuid),public.competition_community_member_delete(),
 public.competition_community_delete(),public.command_competition(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.command_competition(uuid,jsonb) to authenticated;
commit;
