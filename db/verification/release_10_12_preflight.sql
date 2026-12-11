-- READ ONLY. Run in the Supabase SQL Editor before migrations 20261210_10, _11, _12.
-- One SELECT on purpose: the editor shows only the last result. Every ok must be true; stop otherwise.
with fingerprint(sig,digest) as (values
 ('admin_correct_game_match_id(text,uuid,text,text,text)','93e6137c191c67fa8b7b2e7f382ab2af'),
 ('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)','33adc77a28b50f0343dc2e6e7fd615aa'),
 ('create_room_v2(uuid,text,text,integer,text,text,text)','5b6b1b71abcbaf36d4dd98702265ef89'),
 ('guard_finalized_game_v2()','704c89482ce6efee4c385e74620ccfd9'),
 ('read_room_history_v2(uuid,integer,integer,integer)','3cda498774b536029b55d1630760b10b'),
 ('require_room_organizer(uuid)','3d994176be3dab9c68aad520c949e106'),
 ('room_v2_finish(uuid,uuid,text,jsonb,jsonb)','c56678b9f5f997d95b1b083ab6e7b053'),
 ('room_v2_lock(uuid,bigint)','966c847da2e60bb3a025e5e749590cd1'),
 ('room_v2_prepare(uuid,boolean,uuid)','a4241929b56dbde047da135f0ff8dbf5'),
 ('room_v2_receipt(uuid,uuid,text,jsonb)','5ef0f6a5bbd7423938054fcea0ab2ff6'),
 ('rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)','9a17783ece11f6f358ed6d0bb4cca47b')
),
needed_column(tab,col) as (values
 ('rooms','room_mode'),('rooms','phase_v2'),('rooms','lifecycle_contract_version'),('rooms','current_round_no'),('rooms','current_round_state'),('rooms','best_of'),
 ('rooms','allocation_mode'),('rooms','play_style'),('rooms','visibility'),('rooms','version'),('room_members','member_kind'),('room_members','display_name'),('room_members','left_at'),
 ('room_queue_entries','queue_seq'),('room_queue_entries','selected_round_no'),('room_current_players','preparation_id'),('room_current_players','queue_entry_id'),
 ('room_series','complete'),('room_series','rules_version'),('series_games','confirmed_at'),('series_games','confirmed_by'),('series_games','assignments'),
 ('room_game_preparations','rotation'),('room_game_preparations','planned_game_no'),('game_players','slot'),('game_result_revisions','reporter'),
 ('admin_game_corrections','old_match_id'),('profiles','display_name'),('profiles','role'),('profiles','role_approved_at'),
 ('game_profiles','ingame_name'),('game_profiles','current_rank'),('game_profiles','main_roles')
),
needed_function(sig) as (values
 ('public.huy9_is_anonymous_session()'),('public.can_read_game_roster(uuid)'),('public.prepare_game_v2(uuid,bigint,uuid)'),
 ('extensions.digest(text,text)'),('extensions.gen_random_bytes(integer)')
),
new_object(kind,name) as (values
 ('table','game_lobby_codes'),('table','communities'),('table','community_members'),('table','community_requests'),('table','community_invites'),('table','community_posts'),
 ('table','community_post_likes'),('table','community_comments'),('table','community_post_reports'),('table','community_events'),('table','community_rsvps'),('table','community_command_receipts'),
 ('column','series_games.cancelled_at'),('column','room_series.aborted'),('column','rooms.community_event_id')
),
dropped_constraint(tab,con,definition) as (values
 ('series_games','series_games_game_no_check','CHECK (((game_no >= 1) AND (game_no <= 7)))'),
 ('room_game_preparations','room_game_preparations_planned_game_no_check','CHECK (((planned_game_no >= 1) AND (planned_game_no <= 7)))'),
 ('room_game_preparations','room_game_preparations_rotation_check','CHECK ((rotation = ANY (ARRAY[''keep''::text, ''refresh''::text])))')
),
checks(name,ok,detail) as (
 select '01 operator is postgres',current_user='postgres',current_user::text
 union all select '02 release gates are on',coalesce((select create_enabled and operate_enabled and results_locked from public.room_modes_release),false),null
 union all select '03 fingerprint '||f.sig,coalesce(md5(replace(p.prosrc,E'\r\n',E'\n'))=f.digest,false),coalesce(md5(replace(p.prosrc,E'\r\n',E'\n')),'missing')
  from fingerprint f left join pg_proc p on p.oid=to_regprocedure('public.'||f.sig)
 union all select '04 function exists '||sig,to_regprocedure(sig) is not null,null from needed_function
 union all select '05 column exists '||n.tab||'.'||n.col,a.attname is not null,null
  from needed_column n left join pg_attribute a on a.attrelid=to_regclass('public.'||n.tab) and a.attname=n.col and not a.attisdropped
 union all select '06 not applied yet: '||kind||' '||name,
  case kind when 'table' then to_regclass('public.'||name) is null
  else not exists(select from pg_attribute where attrelid=to_regclass('public.'||split_part(name,'.',1)) and attname=split_part(name,'.',2) and not attisdropped) end,null from new_object
 union all select '07 no name clash: functions',count(*)=0,string_agg(p.oid::regprocedure::text,', ') from pg_proc p where p.pronamespace='public'::regnamespace
  and (p.proname like 'communit%' or p.proname like '%\_community' or p.proname in ('list_communities','search_invitable_users','open_event_room','set_room_visibility_v2','set_game_lobby_code_v2',
   'read_game_lobby_code_v2','cancel_game_v2','abort_series_v2','set_room_format_v2','upgrade_series_best_of_v2','prepare_next_series_v2','requeue_room_member_v2','read_room_invite_preview_v2'))
 union all select '08 constraint '||d.con,coalesce(pg_get_constraintdef(c.oid)=d.definition,false),coalesce(pg_get_constraintdef(c.oid),'missing')
  from dropped_constraint d left join pg_constraint c on c.conrelid=to_regclass('public.'||d.tab) and c.conname=d.con
 union all select '09 owner is postgres '||t,coalesce((select relowner::regrole::text='postgres' from pg_class where oid=to_regclass('public.'||t)),false),null
  from unnest(array['rooms','room_series','series_games','room_game_preparations','game_result_revisions','admin_game_corrections']) t
 union all select '10 finalized Game guard is on',exists(select from pg_trigger where tgrelid=to_regclass('public.series_games') and tgname='finalized_game_guard' and tgenabled='O'),null
 union all select '90 info: rooms / open / Games running / accounts',true,
  concat_ws(' / ',(select count(*) from public.rooms),(select count(*) from public.rooms where status='open'),(select count(*) from public.series_games where ended_at is null),(select count(*) from auth.users))
)
select case when bool_and(ok) over() then 'READY' else 'STOP' end as verdict,ok,name,detail from checks order by ok,name;
