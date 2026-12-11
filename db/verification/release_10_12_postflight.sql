-- READ ONLY. Run in the Supabase SQL Editor after migrations 20261210_10, _11, _12.
-- One SELECT on purpose: the editor shows only the last result. Every ok must be true.
with expected(sig,digest,definer,anon,authenticated) as (values
 ('abort_series_v2(uuid,bigint,uuid)','fc2368ed204e364383e957b3d1ba4549',true,false,true),
 ('cancel_game_v2(uuid,bigint,uuid,uuid)','a78306bdbaf5165b43a89ad21e6f2cc6',true,false,true),
 ('command_community(uuid,integer,uuid,jsonb)','886f5c9555c2224d047fbc164fdd79bc',true,false,true),
 ('community_add_member(uuid,uuid)','f72c7eee5968cace08d2322d1948e1f0',true,false,false),
 ('community_bool(jsonb,text)','1e0f9c9edd8411d7f773bab5e73e93cf',false,false,false),
 ('community_event_input(uuid,jsonb)','4046ea58b2dc771fdbbc0ce68c7e7643',true,false,false),
 ('community_event_json(public.community_events,boolean)','70219e4fc9f3f1c199fa74be9258da72',true,false,false),
 ('community_event_status(public.community_events)','383730672865e1bfd3b8d2838dee08dd',true,false,false),
 ('community_finish(uuid,uuid,text,text,jsonb)','b64d2047f8c1298557ec69ab4831524b',true,false,false),
 ('community_id(jsonb,text)','ddeb9758f882bd09eb06c5929de1d924',false,false,false),
 ('community_need(text,text)','f8f8ae722543670a5bc114f7faae0524',false,false,false),
 ('community_person(uuid)','14c8ff447ca3a4e5b4c67e460a00019d',true,false,false),
 ('community_remove_member(uuid,uuid)','20e2746461610928fc3484acb4dbd276',true,false,false),
 ('community_require_uid()','678b1deb7a3db4995a3d9d7e8e5cfc5c',true,false,false),
 ('community_role(uuid,uuid)','3b851b9e31b6baab1df373435ee31a09',true,false,false),
 ('community_settings(jsonb)','0b363f7cdd0fbbf591860e9977765478',false,false,false),
 ('community_summary(public.communities,uuid)','b13f532a57705a9b1eec45fcf10a15aa',true,false,false),
 ('community_text(jsonb,text,integer,integer)','3a65adf3b0a5e033440524c074e1bfd6',false,false,false),
 ('community_uid()','9aa30d81048dbc44e1e3b81f2ba0011c',true,false,false),
 ('create_community(uuid,jsonb)','8f8dec9e564dd04e18efe405dece1141',true,false,true),
 ('list_communities()','88a2129982a32e6697fc740c24e51f0d',true,true,true),
 ('open_event_room(uuid,uuid)','334f284fc85cdddf3720c63f4d995e36',true,false,true),
 ('prepare_next_series_v2(uuid,bigint,uuid,boolean)','c1ff22f07f547e711ea3486befe0d66c',true,false,true),
 ('read_community(uuid)','c2d75ce34537c703bbfeafbeb6d397f4',true,true,true),
 ('read_game_lobby_code_v2(uuid)','41f4ef0d624f2c0715525b8cb4fb552e',true,false,true),
 ('read_room_invite_preview_v2(text)','329ff071745fa8ad47665dc4b8364002',true,false,true),
 ('requeue_room_member_v2(uuid,bigint,uuid,uuid)','00b868e08014376f8535b81ba8d77992',true,false,true),
 ('search_invitable_users(uuid,text)','f3ed9e4f5fe554a5ed829f21063a9858',true,false,true),
 ('set_game_lobby_code_v2(uuid,bigint,uuid,uuid,text)','14e92fc81b71a810f0313bb1bd3f21c9',true,false,true),
 ('set_room_format_v2(uuid,bigint,uuid,text,integer)','f14899ec07e3b29751118b810e47ca6b',true,false,true),
 ('set_room_visibility_v2(uuid,bigint,uuid,text)','72a193a40e8b69f967631f2a34b4ba24',true,false,true),
 ('upgrade_series_best_of_v2(uuid,bigint,uuid,integer)','d988109e0123222ce0561dc4c2a26705',true,false,true),
 ('admin_correct_game_match_id(text,uuid,text,text,text)','aacbe023c1b9ea063dcf542739f38607',false,false,false),
 ('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)','bcec56b13a152cdd575003e80543cbed',true,false,true),
 ('create_room_v2(uuid,text,text,integer,text,text,text)','e7d9a38f4ecb850e47d326dd32747f0d',true,false,true),
 ('guard_finalized_game_v2()','c6b2b45f9531629aa8adc916af2c70ba',false,false,false),
 ('read_room_history_v2(uuid,integer,integer,integer)','bb401a614ae0f4cfcc8eab6102edaa3e',true,false,true),
 ('require_room_organizer(uuid)','f63a41b4f9a4decbaf4a289f76b95988',true,false,false),
 ('rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)','eeea6423fae45ccc6a07d1a4f8b7faca',true,false,true)
),
new_table(name) as (values
 ('game_lobby_codes'),('communities'),('community_members'),('community_requests'),('community_invites'),('community_posts'),('community_post_likes'),
 ('community_comments'),('community_post_reports'),('community_events'),('community_rsvps'),('community_command_receipts')
),
checks(name,ok,detail) as (
 select '01 source '||e.sig,coalesce(md5(replace(p.prosrc,E'\r\n',E'\n'))=e.digest,false),coalesce(md5(replace(p.prosrc,E'\r\n',E'\n')),'missing')
  from expected e left join pg_proc p on p.oid=to_regprocedure('public.'||e.sig)
 union all select '02 access '||e.sig,coalesce(p.prosecdef=e.definer and p.proowner::regrole::text='postgres' and p.proconfig::text like '%search\_path=pg\_catalog%'
   and has_function_privilege('anon',p.oid,'EXECUTE')=e.anon and has_function_privilege('authenticated',p.oid,'EXECUTE')=e.authenticated
   and not has_function_privilege('service_role',p.oid,'EXECUTE')
   and not exists(select from aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a where a.grantee=0),false),p.proacl::text
  from expected e left join pg_proc p on p.oid=to_regprocedure('public.'||e.sig)
 union all select '03 unexpected Community function',count(*)=0,string_agg(p.oid::regprocedure::text,', ') from pg_proc p where p.pronamespace='public'::regnamespace
  and (p.proname like 'communit%' or p.proname like '%\_community') and p.oid not in (select to_regprocedure('public.'||sig)::oid from expected where to_regprocedure('public.'||sig) is not null)
 union all select '04 table private '||t.name,coalesce(c.relrowsecurity and not exists(select from unnest(array['anon','authenticated','service_role']) r
   where has_table_privilege(r,c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'))
   and not exists(select from aclexplode(c.relacl) a where a.grantee=0),false),c.relacl::text
  from new_table t left join pg_class c on c.oid=to_regclass('public.'||t.name)
 union all select '05 sequence private '||s,coalesce(not exists(select from unnest(array['anon','authenticated','service_role']) r where has_sequence_privilege(r,to_regclass('public.'||s),'USAGE,SELECT,UPDATE'))
   and to_regclass('public.'||s) is not null,false),null from unnest(array['community_requests_seq_seq','community_rsvps_seq_seq']) s
 union all select '06 column '||n,exists(select from pg_attribute where attrelid=to_regclass('public.'||split_part(n,'.',1)) and attname=split_part(n,'.',2) and not attisdropped),null
  from unnest(array['series_games.cancelled_at','room_series.aborted','rooms.community_event_id']) n
 union all select '07 column nullable '||n,coalesce((select not attnotnull from pg_attribute where attrelid=to_regclass('public.'||split_part(n,'.',1)) and attname=split_part(n,'.',2)),false),null
  from unnest(array['game_result_revisions.match_id','admin_game_corrections.old_match_id']) n
 union all select '08 constraint '||d.con,coalesce(pg_get_constraintdef(c.oid) like d.pattern,false),coalesce(pg_get_constraintdef(c.oid),'missing') from (values
   ('series_games','series_games_game_no_check','%game_no <= 99%'),('room_game_preparations','room_game_preparations_planned_game_no_check','%planned_game_no <= 99%'),
   ('room_game_preparations','room_game_preparations_rotation_check','%requeue%')) d(tab,con,pattern)
  left join pg_constraint c on c.conrelid=to_regclass('public.'||d.tab) and c.conname=d.con
 union all select '09 release gates are on',coalesce((select create_enabled and operate_enabled and results_locked from public.room_modes_release),false),null
 union all select '10 finalized Game guard is on',exists(select from pg_trigger where tgrelid=to_regclass('public.series_games') and tgname='finalized_game_guard' and tgenabled='O'),null
 union all select '90 info: rooms / open / Games running / accounts (compare with preflight)',true,
  concat_ws(' / ',(select count(*) from public.rooms),(select count(*) from public.rooms where status='open'),(select count(*) from public.series_games where ended_at is null),(select count(*) from auth.users))
)
select case when bool_and(ok) over() then 'DONE' else 'STOP' end as verdict,ok,name,detail from checks order by ok,name;
