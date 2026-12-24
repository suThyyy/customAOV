-- READ ONLY. Run in the Supabase SQL Editor before migrations 20261222_24, _25, _26.
-- One SELECT on purpose: the editor shows only the last result. Every ok must be true; stop otherwise.
with fingerprint(sig,digest) as (values
 ('command_community(uuid,integer,uuid,jsonb)','d7b2852ec74ef2ed83d2e5ec21f2fae5'),
 ('command_competition(uuid,jsonb)','ed902f92244862b7dd0c4a2ec2ea6fd8'),
 ('command_competition_room(uuid,bigint,uuid,jsonb)','9edb611f394a04c2d9f90af35b37d39c'),
 ('community_require_uid()','678b1deb7a3db4995a3d9d7e8e5cfc5c'),
 ('competition_integrity()','54f938a8fbd7205d0ed29b12f5b2be78'),
 ('competition_lock()','e467952a5b0abd5bb78ecdd2cf263541'),
 ('confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)','6a36f63ec4a5d1150f89449f05329e78'),
 ('control_broadcast(uuid,text,text,bigint,jsonb)','6bf5ca8fa085a2613e345492542097ff'),
 ('open_event_room(uuid,uuid)','334f284fc85cdddf3720c63f4d995e36'),
 ('read_broadcast(uuid)','c4474988415d12828686a24b9effb611'),
 ('read_community(uuid)','c2d75ce34537c703bbfeafbeb6d397f4'),
 ('report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)','020a100f7367b5293997452f96060d2e')
),
anchor(sig,part) as (values
 ('open_event_room(uuid,uuid)','interval ''15 minutes'''),
 ('request_game_uid_change(text)','interval ''30 days'''),
 ('competition_integrity()','t.state<>''COMPLETED'''),
 ('command_competition(uuid,jsonb)','t.state<>''COMPLETED''')
),
needed_function(sig) as (values
 ('public.assign_platform_role(uuid,text,text,text)'),('public.huy9_is_anonymous_session()'),('public.create_community(uuid,jsonb)'),
 ('public.community_remove_member(uuid,uuid)'),('extensions.digest(text,text)'),('extensions.gen_random_bytes(integer)')
),
needed_column(tab,col) as (values
 ('auth.users','email'),('auth.users','email_confirmed_at'),('auth.users','is_anonymous'),
 ('public.profiles','display_name'),('public.profiles','role'),('public.profiles','role_approved_at'),
 ('public.game_profiles','ingame_name'),('public.rooms','host_user_id'),('public.rooms','community_event_id'),('public.rooms','competition_tournament_id'),
 ('public.communities','owner_id'),('public.communities','deleted_at'),('public.community_post_reports','dismissed_at'),
 ('public.competition_tournaments','btc_id'),('public.competition_tournaments','format'),('public.room_broadcasts','frame'),('public.room_broadcasts','link'),
 ('public.series_hero_catalog','hero')
),
new_table(name) as (values
 ('admin_audit'),('account_restrictions'),('app_maintenance'),('platform_notifications'),('platform_role_invites'),('app_settings'),('app_setting_revisions'),
 ('app_assets'),('series_hero_base'),('platform_reports'),('announcements'),('announcement_reads')
),
new_function(name) as (select unnest(array[
 'accept_role_invite','account_restriction','announcement_json','apply_app_config','cancel_tournament_as_platform','check_app_config',
 'close_room_as_platform','color_contrast','color_luminance','commit_app_config','community_is_locked','config_diff',
 'config_fail','config_keys','config_number','config_text','create_role_invite','guard_broadcast_feature',
 'guard_cancelled_tournament','guard_community_feature','guard_locked_community','guard_muted_author','guard_platform_hidden_post','guard_post_length',
 'guard_registration','guard_room_feature','guard_tournament_feature','install_platform_write_guards','lift_restriction','list_admin_audit',
 'list_announcements','list_platform_accounts','list_platform_reports','list_platform_targets','list_role_invites','maintenance_active',
 'maintenance_label','mark_inbox_read','moderate_content','notify_community_request','platform_append_only','platform_feature',
 'platform_fold','platform_limit','platform_log','platform_name','platform_notify','platform_reason',
 'platform_report_rows','platform_role_of','platform_stop_room','platform_target','platform_write_guard','read_app_asset',
 'read_app_config','read_app_config_admin','read_app_inbox','read_community_lock','read_platform_account','read_platform_overview',
 'reassign_lead','report_content','require_super_admin','restrict_account','restriction_json','restriction_label',
 'revoke_role_invite','rollback_app_config','save_announcement','set_community_lock','set_platform_role','start_maintenance',
 'stop_announcement','stop_maintenance','upload_app_asset'
])),
checks(name,ok,detail) as (
 select '01 operator is postgres',current_user='postgres',current_user::text
 union all select '02 release gates are on',coalesce((select create_enabled and operate_enabled and results_locked from public.room_modes_release),false),null
 union all select '03 fingerprint '||f.sig,coalesce(md5(replace(p.prosrc,E'\r\n',E'\n'))=f.digest,false),coalesce(md5(replace(p.prosrc,E'\r\n',E'\n')),'missing')
  from fingerprint f left join pg_proc p on p.oid=to_regprocedure('public.'||f.sig)
 union all select '04 patch anchor '||a.sig,coalesce(length(p.prosrc)-length(replace(p.prosrc,a.part,''))=length(a.part) and p.proowner::regrole::text='postgres',false),p.proowner::regrole::text
  from anchor a left join pg_proc p on p.oid=to_regprocedure('public.'||a.sig)
 union all select '05 function exists '||sig,to_regprocedure(sig) is not null,null from needed_function
 union all select '06 column exists '||n.tab||'.'||n.col,a.attname is not null,null
  from needed_column n left join pg_attribute a on a.attrelid=to_regclass(n.tab) and a.attname=n.col and not a.attisdropped
 union all select '07 not applied yet: table '||name,to_regclass('public.'||name) is null,null from new_table
 union all select '08 no name clash: functions',count(*)=0,string_agg(p.oid::regprocedure::text,', ') from pg_proc p
  where p.pronamespace='public'::regnamespace and p.proname in (select name from new_function)
 union all select '09 every public table is owned by postgres',count(*)=0,string_agg(c.relname,', ') from pg_class c
  where c.relnamespace='public'::regnamespace and c.relkind in ('r','p') and c.relowner::regrole::text<>'postgres'
 union all select '10 postgres may add a trigger and foreign keys to auth.users',has_table_privilege('auth.users','TRIGGER') and has_table_privilege('auth.users','REFERENCES') and has_table_privilege('auth.users','SELECT'),null
 union all select '11 tournament state constraint',coalesce(pg_get_constraintdef(c.oid) like '%''COMPLETED''%' and pg_get_constraintdef(c.oid) not like '%CANCELLED%',false),coalesce(pg_get_constraintdef(c.oid),'missing')
  from (values(1)) one left join pg_constraint c on c.conrelid=to_regclass('public.competition_tournaments') and c.conname='competition_tournaments_state_check'
 union all select '12 at least one approved Super Admin with a verified email',count(*)>0,count(*)::text from public.profiles p join auth.users u on u.id=p.id
  where p.role='admin' and p.role_approved_at is not null and u.email_confirmed_at is not null
 union all select '91 info: Games running',true,(select count(*)::text from public.series_games where ended_at is null)
 union all select '90 info: accounts / rooms / communities / tournaments / heroes',true,
  concat_ws(' / ',(select count(*) from auth.users),(select count(*) from public.rooms),(select count(*) from public.communities),(select count(*) from public.competition_tournaments),(select count(*) from public.series_hero_catalog))
)
select case when bool_and(ok) over() then 'READY' else 'STOP' end as verdict,ok,name,detail from checks order by ok,name;
