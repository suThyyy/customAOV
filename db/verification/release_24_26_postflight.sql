-- READ ONLY. Run in the Supabase SQL Editor after migrations 20261222_24, _25, _26, before anyone changes the configuration.
-- One SELECT on purpose: the editor shows only the last result. Every ok must be true.
with expected(sig,digest,definer,anon,authenticated) as (values
 ('accept_role_invite(text)','dd424afc98993dd200c84272f4e259bc',true,false,true),
 ('account_restriction(uuid)','144e1ae1b759905c48655608e2d16a5b',true,false,false),
 ('announcement_json(public.announcements)','8440ec7606c8149b0ec122511bb2b77b',true,false,false),
 ('apply_app_config(text,integer,jsonb,text)','5a1e72d21493426f2460946ce812a6ca',true,false,true),
 ('cancel_tournament_as_platform(uuid,text,text)','b7c5c8354495e299ba6d3f74d4052ec2',true,false,true),
 ('check_app_config(text,jsonb)','09a442b9b8e2e983b72ce5e051605f19',true,false,false),
 ('close_room_as_platform(uuid,text)','b9b822cc616c5d1c4cb66f87d94e7b0e',true,false,true),
 ('color_contrast(text,text)','3003137ba5e4472fb78818cd6d5c3a29',false,false,false),
 ('color_luminance(text)','f8f3e8951c74d64842827fc05cfcfda0',false,false,false),
 ('command_competition(uuid,jsonb)','3f9933046151a863d00413b8cdb2262e',true,false,true),
 ('commit_app_config(uuid,text,integer,jsonb,text,integer)','72e87f65550d50c1f012aa10a9aec733',true,false,false),
 ('community_is_locked(uuid)','b1608a613a353359dd9e63d14eed49fe',true,false,false),
 ('competition_integrity()','0bf8e2b75d982dffec2cdba46a3f5efc',true,false,false),
 ('config_diff(jsonb,jsonb,text)','4970390ef8944c32bad6c75e8ebd98ae',false,false,false),
 ('config_fail(text)','b4ed126465681f4ec9243c51cc28be38',false,false,false),
 ('config_keys(jsonb,text[])','d4740ed7378e8f639302dd92c0c27178',false,false,false),
 ('config_number(jsonb,text,numeric,numeric,numeric)','6a563a6d565b65b179ccbb03190de106',false,false,false),
 ('config_text(jsonb,text,integer,integer)','0752e60583c56c106927f83ab70f95dd',false,false,false),
 ('create_role_invite(text,text)','b4eb280224df18e15b2e523278678ded',true,false,true),
 ('guard_broadcast_feature()','3bc7d8c91105bebb534670eb10540490',true,false,false),
 ('guard_cancelled_tournament()','5ec4fe364248359dc802fec4676c6562',true,false,false),
 ('guard_community_feature()','60447318245d1ca466b206f8fa976d7a',true,false,false),
 ('guard_locked_community()','0f5b384cdee5a6454f95775449d5bbbf',true,false,false),
 ('guard_muted_author()','3feb304573c375c72158c10ce67d0f19',true,false,false),
 ('guard_platform_hidden_post()','93e124f89d55b2b6e2f7b127c1dc41a3',true,false,false),
 ('guard_post_length()','68774409ca62911dfdcdd3aafceb8390',true,false,false),
 ('guard_registration()','a9184c732f311cbd47d216d7f8b0639c',true,false,false),
 ('guard_room_feature()','ede7e0f3c4c35e95bcde6409c75fd5c4',true,false,false),
 ('guard_tournament_feature()','56a71f2d1ca5ebaf6092375c56a69a2b',true,false,false),
 ('install_platform_write_guards()','0ba8c1e97dc496567ade3ce72fc056e4',false,false,false),
 ('lift_restriction(uuid,text)','d7c52b88b80d25b85b7306232f1c4d31',true,false,true),
 ('list_admin_audit(text,text,integer,integer)','72c2c2204a225d6a84e197df3a6dfc0c',true,false,true),
 ('list_announcements()','9eb9b7341922f07974a101e488e9453c',true,false,true),
 ('list_platform_accounts(text,text,integer,integer)','30537129ca71a29868d83f79c7a63376',true,false,true),
 ('list_platform_reports()','572924f16ce61af50aa7bd5b8cee01f4',true,false,true),
 ('list_platform_targets(text,text,integer,integer)','5908fffd63627286a4d8121b53088654',true,false,true),
 ('list_role_invites()','f2065356f84742f1e24bbe73fa8a0e19',true,false,true),
 ('maintenance_active()','5d6eb75d2e9ac53a682535b06a5d29b7',true,false,false),
 ('maintenance_label(public.app_maintenance)','4a327f4cc7f24208208dbc46fa019b20',false,false,false),
 ('mark_inbox_read(uuid[],bigint[])','d08878562d5be4a89dbe3e6a67868ab8',true,false,true),
 ('moderate_content(text,uuid,text,text)','0a48258605b4f9a219dce7017a5b4e0c',true,false,true),
 ('notify_community_request()','bf90473ad368f1ea5f8eff500a266adc',true,false,false),
 ('open_event_room(uuid,uuid)','70064f35491b03edfcc31be09b83d60a',true,false,true),
 ('platform_append_only()','cb9ba93c30420f545dce6f778b86567e',false,false,false),
 ('platform_feature(text)','ff37e570593444890a68531bd898a74d',true,false,false),
 ('platform_fold(text)','9b8c21ea4ac8535c6d0dc858161ba71c',false,false,false),
 ('platform_limit(text)','1b24b4dfb757fbf07135efd033fa78da',true,false,false),
 ('platform_log(uuid,text,text,text,text,text,text,text,jsonb)','0f545dfa3439bb56981b151c82b96d2f',true,false,false),
 ('platform_name(uuid)','688334a1b0c2e197a5df37b8d38106f4',true,false,false),
 ('platform_notify(uuid,text,text,text,text)','314f88db95e2cc70d21d3e7be6c4ab34',true,false,false),
 ('platform_reason(text)','e41696fbdb57632806d62de71d1b3d92',false,false,false),
 ('platform_report_rows()','cc3e6e0ef6cddd436966757113e34958',true,false,false),
 ('platform_role_of(uuid)','d8d51206e7b640516b5f11e6606cae99',true,false,false),
 ('platform_stop_room(uuid)','7886a944298b75c2baad4d9fffa1903a',true,false,false),
 ('platform_target(uuid,uuid)','ea0a0cd2e4ca069632f96ca20fe8255a',true,false,false),
 ('platform_write_guard()','24449e89d8d2ebb7bb8d079f6dde6e97',true,false,false),
 ('read_app_asset(uuid)','abf25659d6c92a25525654a820df25d1',true,true,true),
 ('read_app_config()','c6f708e60cbae2508eb10c4110dfdd89',true,true,true),
 ('read_app_config_admin(text)','8bd940e7c5aacb6f137bfbf8d1973326',true,false,true),
 ('read_app_inbox()','ee899ffa231f3492f4f410d22624a298',true,true,true),
 ('read_broadcast(uuid)','d844680f2110fdb0e90e0fe8c363bcc0',true,true,true),
 ('read_community_lock(uuid)','c1564cbde69288ba1c018e21427d5bf6',true,true,true),
 ('read_platform_account(uuid)','1e111b6c5549270b6469aa8c5d51be4b',true,false,true),
 ('read_platform_overview()','220534cd497c78652f8319ae2c585ff1',true,false,true),
 ('reassign_lead(text,uuid,uuid,uuid,text)','35114a8c562dd267a63942529aea5f62',true,false,true),
 ('report_content(text,uuid,text)','af74df239e524648a5542cfcb49e4777',true,false,true),
 ('require_super_admin()','f1a62876cc1192d4c72d0cba4185f1ab',true,false,false),
 ('restrict_account(uuid,text,integer,text)','35b83c48ebb46bfe5ac58de7c9d3ad51',true,false,true),
 ('restriction_json(public.account_restrictions)','1e3d803ff6bff1a478a3ea2a48bf6b84',false,false,false),
 ('restriction_label(public.account_restrictions)','fda63622fcbfac72c2396ffca8d769b9',false,false,false),
 ('revoke_role_invite(uuid)','f517457589867d0e7d45b84d33496f15',true,false,true),
 ('rollback_app_config(text,integer,integer,text)','1296a1be42f4ab3c01e81cdd1fee2681',true,false,true),
 ('save_announcement(uuid,integer,jsonb)','3e253aecd6761d45a1f287bb6fef4950',true,false,true),
 ('set_community_lock(uuid,boolean,text)','01705120f595b285b33701fdfdc7bf93',true,false,true),
 ('set_platform_role(uuid,text,text,text)','ea49279dca03e5198a4a5ced006b5956',true,false,true),
 ('start_maintenance(integer,integer,text)','4fa5c16951f103dcb959c67bd62603c4',true,false,true),
 ('stop_announcement(uuid)','fd404bc75b7ab86d85a695fa5fe752f4',true,false,true),
 ('stop_maintenance()','523ef9ab6918dde778509adbbeaa412e',true,false,true),
 ('upload_app_asset(text,text)','d7b8cd45ec61100173e0fd9bb87b051e',true,false,true)
),
new_table(name) as (values
 ('admin_audit'),('account_restrictions'),('app_maintenance'),('platform_notifications'),('platform_role_invites'),('app_settings'),('app_setting_revisions'),
 ('app_assets'),('series_hero_base'),('platform_reports'),('announcements'),('announcement_reads')
),
expected_trigger(tab,trg) as (values
 ('public.admin_audit','admin_audit_row'),
 ('public.admin_audit','admin_audit_truncate'),
 ('public.app_assets','app_assets_row'),
 ('public.app_setting_revisions','app_setting_revisions_row'),
 ('public.app_setting_revisions','app_setting_revisions_truncate'),
 ('auth.users','platform_registration'),
 ('public.communities','community_locked_edit'),
 ('public.communities','platform_community_feature'),
 ('public.community_comments','account_muted'),
 ('public.community_comments','community_locked'),
 ('public.community_events','community_locked'),
 ('public.community_events','community_locked_edit'),
 ('public.community_invites','community_locked'),
 ('public.community_members','community_locked'),
 ('public.community_members','community_locked_edit'),
 ('public.community_post_likes','community_locked'),
 ('public.community_posts','account_muted'),
 ('public.community_posts','community_locked'),
 ('public.community_posts','community_locked_edit'),
 ('public.community_posts','platform_hidden_post'),
 ('public.community_posts','platform_post_length'),
 ('public.community_requests','community_locked'),
 ('public.community_requests','community_request_notice'),
 ('public.community_rsvps','community_locked'),
 ('public.competition_lineups','tournament_cancelled'),
 ('public.competition_matches','tournament_cancelled'),
 ('public.competition_registrations','tournament_cancelled'),
 ('public.competition_team_requests','community_locked'),
 ('public.competition_teams','community_locked'),
 ('public.competition_tournaments','community_locked'),
 ('public.competition_tournaments','platform_tournament_feature'),
 ('public.competition_tournaments','tournament_cancelled'),
 ('public.room_broadcasts','platform_broadcast_feature'),
 ('public.rooms','platform_room_feature'),
 ('public.rooms','tournament_cancelled')
),
checks(name,ok,detail) as (
 select '01 source '||e.sig,coalesce(md5(replace(p.prosrc,E'\r\n',E'\n'))=e.digest,false),coalesce(md5(replace(p.prosrc,E'\r\n',E'\n')),'missing')
  from expected e left join pg_proc p on p.oid=to_regprocedure('public.'||e.sig)
 union all select '02 access '||e.sig,coalesce(p.prosecdef=e.definer and p.proowner::regrole::text='postgres' and p.proconfig::text like '%search\_path=pg\_catalog%'
   and has_function_privilege('anon',p.oid,'EXECUTE')=e.anon and has_function_privilege('authenticated',p.oid,'EXECUTE')=e.authenticated
   and not has_function_privilege('service_role',p.oid,'EXECUTE')
   and not exists(select from aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a where a.grantee=0),false),p.proacl::text
  from expected e left join pg_proc p on p.oid=to_regprocedure('public.'||e.sig)
 union all select '03 game name change uses the configured days',coalesce(p.prosrc like '%make_interval(days=>public.platform_limit(''uid''))%' and p.prosrc not like '%30 days%'
   and p.prosecdef and not has_function_privilege('anon',p.oid,'EXECUTE') and has_function_privilege('authenticated',p.oid,'EXECUTE'),false),null
  from (values(1)) one left join pg_proc p on p.oid=to_regprocedure('public.request_game_uid_change(text)')
 union all select '04 table private '||t.name,coalesce(c.relrowsecurity and not exists(select from unnest(array['anon','authenticated','service_role']) r
   where has_table_privilege(r,c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'))
   and not exists(select from aclexplode(c.relacl) a where a.grantee=0),false),c.relacl::text
  from new_table t left join pg_class c on c.oid=to_regclass('public.'||t.name)
 union all select '05 sequence private '||s,coalesce(not exists(select from unnest(array['anon','authenticated','service_role']) r where has_sequence_privilege(r,to_regclass('public.'||s),'USAGE,SELECT,UPDATE'))
   and to_regclass('public.'||s) is not null,false),null from unnest(array['admin_audit_id_seq','platform_notifications_id_seq']) s
 union all select '06 write guard covers every public table',count(*)=0,string_agg(c.relname,', ') from pg_class c
  where c.relnamespace='public'::regnamespace and c.relkind in ('r','p') and not c.relispartition and c.relname not in ('announcement_reads','platform_notifications')
   and not exists(select from pg_trigger g where g.tgrelid=c.oid and g.tgname='a0_platform_write_guard' and g.tgenabled='O' and g.tgfoid=to_regprocedure('public.platform_write_guard()'))
 union all select '07 trigger '||e.tab||'.'||e.trg,exists(select from pg_trigger g where g.tgrelid=to_regclass(e.tab) and g.tgname=e.trg and g.tgenabled='O'),null from expected_trigger e
 union all select '08 column '||n,exists(select from pg_attribute where attrelid=to_regclass('public.'||split_part(n,'.',1)) and attname=split_part(n,'.',2) and not attisdropped),null
  from unnest(array['community_posts.platform_hidden_at','communities.locked_at','communities.lock_reason','competition_tournaments.cancelled_at','competition_tournaments.cancel_reason']) n
 union all select '09 tournament can be cancelled',coalesce(pg_get_constraintdef(c.oid) like '%CANCELLED%',false),null
  from (values(1)) one left join pg_constraint c on c.conrelid=to_regclass('public.competition_tournaments') and c.conname='competition_tournaments_state_check'
 union all select '10 configuration is at version 1',count(*)=4 and bool_and(version=1),string_agg(key||' '||version,', ') from public.app_settings
 union all select '11 switches are all on',bool_and((value->k)='true'::jsonb),null from public.app_settings,unnest(array['reg','quick','room','comm','cup','se','de','gk','obs']) k where key='settings'
 union all select '12 hero list unchanged',(select count(*) from public.series_hero_base)=(select count(*) from public.series_hero_catalog)
  and not exists(select hero from public.series_hero_base except select hero from public.series_hero_catalog),(select count(*)::text from public.series_hero_catalog)
 union all select '13 nobody restricted, no maintenance, no audit yet',not exists(select from public.account_restrictions) and not exists(select from public.app_maintenance) and not exists(select from public.admin_audit),null
 union all select '14 release gates are on',coalesce((select create_enabled and operate_enabled and results_locked from public.room_modes_release),false),null
 union all select '90 info: accounts / rooms / communities / tournaments / heroes (compare with preflight)',true,
  concat_ws(' / ',(select count(*) from auth.users),(select count(*) from public.rooms),(select count(*) from public.communities),(select count(*) from public.competition_tournaments),(select count(*) from public.series_hero_catalog))
)
select case when bool_and(ok) over() then 'DONE' else 'STOP' end as verdict,ok,name,detail from checks order by ok,name;
