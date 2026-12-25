-- Platform admin, part 1 of 3: audit, account restrictions, maintenance guard, role management, role invites.
-- Contract: docs/PLATFORM_ADMIN_CONTRACT.md. Local review only; applying to Supabase needs a separate Owner approval,
-- after 20261222_23. Must run as postgres. Every table is RPC-only (RLS on, no client grants).
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regclass('public.room_broadcasts') is null or to_regclass('public.competition_tournaments') is null
  or to_regprocedure('public.assign_platform_role(uuid,text,text,text)') is null then raise exception 'Apply 20261222_23 first'; end if;
end $$;

create table public.admin_audit(
 id bigint generated always as identity primary key,
 at timestamptz not null default statement_timestamp(),
 actor_id uuid not null references auth.users(id),
 area text not null check(area in ('acc','mod','ann','cat','ui','set')),
 summary text not null check(length(summary) between 1 and 400),
 target_kind text,
 target_id text,
 before_value text,
 after_value text,
 changes jsonb not null default '[]' check(jsonb_typeof(changes)='array'),
 reason text
);
create index admin_audit_recent on public.admin_audit(at desc,id desc);
create function public.platform_append_only() returns trigger
language plpgsql set search_path=pg_catalog as $$
begin raise exception 'append_only_record'; end $$;
create trigger admin_audit_row before update or delete on public.admin_audit for each row execute function public.platform_append_only();
create trigger admin_audit_truncate before truncate on public.admin_audit for each statement execute function public.platform_append_only();

create table public.account_restrictions(
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id),
 kind text not null check(kind in ('mute','lock')),
 days integer check(days in (1,7,30)),
 reason text not null check(length(reason) between 3 and 200),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp(),
 until timestamptz,
 lifted_at timestamptz,
 lifted_by uuid references auth.users(id),
 check(kind='lock' or days is null),
 check((days is null)=(until is null))
);
create unique index account_one_restriction on public.account_restrictions(user_id) where lifted_at is null;

-- One row. starts_at in the future is an announced window; no row means normal operation.
create table public.app_maintenance(
 one boolean primary key default true check(one),
 starts_at timestamptz not null,
 minutes integer not null check(minutes between 5 and 1440),
 started_by uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp()
);

create table public.platform_notifications(
 id bigint generated always as identity primary key,
 user_id uuid not null references auth.users(id),
 kind text not null,
 title text not null check(length(title) between 1 and 120),
 body text not null default '' check(length(body)<=500),
 link text,
 created_at timestamptz not null default statement_timestamp(),
 read_at timestamptz
);
create index platform_notifications_user on public.platform_notifications(user_id,id desc);

create table public.platform_role_invites(
 id uuid primary key default gen_random_uuid(),
 email text not null check(email=lower(btrim(email)) and length(email)<=254),
 token_hash text not null unique check(length(token_hash)=64),
 reason text not null,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp(),
 expires_at timestamptz not null,
 used_at timestamptz,
 used_by uuid references auth.users(id),
 revoked_at timestamptz
);
create unique index platform_one_pending_invite on public.platform_role_invites(email) where used_at is null and revoked_at is null;

do $$ declare t text; begin
 foreach t in array array['admin_audit','account_restrictions','app_maintenance','platform_notifications','platform_role_invites'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 end loop;
end $$;
revoke all on sequence public.admin_audit_id_seq,public.platform_notifications_id_seq from public,anon,authenticated,service_role;

-- Internal helpers (no client grants).
create function public.platform_role_of(p_user uuid) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
 select coalesce((select case when role='organizer' and role_approved_at is not null then 'admin'
  when role='admin' and role_approved_at is not null then 'super_admin' else 'user' end
  from public.profiles where id=p_user),'user')
$$;

-- Every platform admin RPC starts here. SHARE serializes with a concurrent role change of the caller.
create function public.require_super_admin() returns uuid
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=auth.uid();
begin
 if me is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session()
 then raise exception 'not_authenticated' using errcode='42501'; end if;
 perform 1 from public.profiles where id=me and role='admin' and role_approved_at is not null for share;
 if not found then raise exception 'not_super_admin' using errcode='42501'; end if;
 if coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'mfa_required' using errcode='42501'; end if;
 return me;
end $$;

create function public.platform_reason(p_reason text) returns text
language plpgsql immutable set search_path=pg_catalog as $$
begin
 if p_reason is null or length(btrim(p_reason)) not between 3 and 200 then raise exception 'reason_required'; end if;
 return btrim(p_reason);
end $$;

create function public.platform_name(p_user uuid) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
 select left(public.community_person(p_user)->>'display_name',80)
$$;

-- Diacritic-insensitive Vietnamese search, independent of the database locale.
create function public.platform_fold(p text) returns text
language sql immutable set search_path=pg_catalog as $$
 select translate(lower(normalize(coalesce(p,''),NFC)),
  'áàảãạăắằẳẵặâấầẩẫậéèẻẽẹêếềểễệíìỉĩịóòỏõọôốồổỗộơớờởỡợúùủũụưứừửữựýỳỷỹỵđÁÀẢÃẠĂẮẰẲẴẶÂẤẦẨẪẬÉÈẺẼẸÊẾỀỂỄỆÍÌỈĨỊÓÒỎÕỌÔỐỒỔỖỘƠỚỜỞỠỢÚÙỦŨỤƯỨỪỬỮỰÝỲỶỸỴĐ',
  repeat('a',17)||repeat('e',11)||repeat('i',5)||repeat('o',17)||repeat('u',11)||repeat('y',5)||'d'||
  repeat('a',17)||repeat('e',11)||repeat('i',5)||repeat('o',17)||repeat('u',11)||repeat('y',5)||'d')
$$;

create function public.platform_log(p_actor uuid,p_area text,p_summary text,p_kind text,p_target text,
 p_before text default null,p_after text default null,p_reason text default null,p_changes jsonb default '[]') returns void
language sql security definer set search_path=pg_catalog,public as $$
 insert into public.admin_audit(actor_id,area,summary,target_kind,target_id,before_value,after_value,reason,changes)
 values(p_actor,p_area,left(p_summary,400),p_kind,p_target,p_before,p_after,p_reason,p_changes)
$$;

create function public.platform_notify(p_user uuid,p_kind text,p_title text,p_body text default '',p_link text default null) returns void
language sql security definer set search_path=pg_catalog,public as $$
 insert into public.platform_notifications(user_id,kind,title,body,link)
 select p_user,p_kind,left(p_title,120),left(coalesce(p_body,''),500),p_link where p_user is not null
$$;

create function public.account_restriction(p_user uuid) returns public.account_restrictions
language sql stable security definer set search_path=pg_catalog,public as $$
 select r from public.account_restrictions r
 where r.user_id=p_user and r.lifted_at is null and (r.until is null or r.until>clock_timestamp())
$$;
create function public.restriction_label(r public.account_restrictions) returns text
language sql immutable set search_path=pg_catalog as $$
 select case when r.kind='mute' then 'Cấm đăng' when r.days is null then 'Khóa vĩnh viễn' else 'Khóa '||r.days||' ngày' end
$$;
create function public.restriction_json(r public.account_restrictions) returns jsonb
language sql stable set search_path=pg_catalog,public as $$
 select case when r.id is null then null else jsonb_build_object('kind',r.kind,'days',r.days,'until',r.until,'reason',r.reason,'since',r.created_at) end
$$;

create function public.maintenance_active() returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select exists(select from public.app_maintenance where starts_at<=clock_timestamp())
$$;

-- The enforcement point for locked accounts and maintenance. Statement-level triggers on every public table
-- cover direct grants and every present or future SECURITY DEFINER RPC, including sessions that are already open.
create function public.platform_write_guard() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=auth.uid(); stack text;
begin
 if me is null then return null; end if;
 if (public.account_restriction(me)).kind='lock' then raise exception 'account_locked'; end if;
 if not public.maintenance_active() or public.platform_role_of(me)='super_admin' then return null; end if;
 -- Results of a Game that is already running can still be recorded; nothing new can start.
 if not (tg_op='INSERT' and tg_table_name in ('series_games','competition_lineups','rooms')) then
  get diagnostics stack=pg_context;
  if stack ~ '(?n)^PL/pgSQL function (public\.)?(confirm_game_result_v2|report_series_result|command_competition_room)\(' then return null; end if;
 end if;
 raise exception 'maintenance';
end $$;
-- Later migrations that create tables must call this again; tests assert complete coverage.
create function public.install_platform_write_guards() returns integer
language plpgsql security invoker set search_path=pg_catalog,public as $$
declare t record; n integer:=0;
begin
 if current_user<>'postgres' then raise exception 'Database operator required' using errcode='42501'; end if;
 for t in select c.relname from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','p') and not c.relispartition
  and c.relname not in ('announcement_reads','platform_notifications')
  and not exists(select from pg_trigger g where g.tgrelid=c.oid and g.tgname='a0_platform_write_guard') loop
  execute format('create trigger a0_platform_write_guard before insert or update or delete on public.%I for each statement execute function public.platform_write_guard()',t.relname);
  n:=n+1;
 end loop;
 return n;
end $$;

create function public.guard_muted_author() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if (public.account_restriction(new.author_id)).kind='mute' then raise exception 'account_muted'; end if;
 return new;
end $$;
create trigger account_muted before insert on public.community_posts for each row execute function public.guard_muted_author();
create trigger account_muted before insert on public.community_comments for each row execute function public.guard_muted_author();

-- Accounts.
create function public.list_platform_accounts(p_query text default '',p_filter text default 'all',p_limit integer default 20,p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare q text:=btrim(public.platform_fold(p_query)); result jsonb;
begin
 perform public.require_super_admin();
 if p_filter is null or p_filter not in ('all','admin','user','super_admin','restricted') or p_limit is null or p_limit not between 1 and 50
  or p_offset is null or p_offset<0 or length(q)>80 then raise exception 'invalid_input'; end if;
 with matched as (
  select u.id,public.platform_role_of(u.id) role,public.account_restriction(u.id) lock,p.created_at,p.avatar_url,
   public.community_person(u.id) person
  from auth.users u join public.profiles p on p.id=u.id left join public.game_profiles g on g.user_id=u.id
  where not coalesce(u.is_anonymous,false)
   and (q='' or position(q in public.platform_fold(p.display_name))>0 or position(q in public.platform_fold(g.ingame_name))>0)
 ), filtered as (
  select * from matched where p_filter='all' or p_filter=role or (p_filter='restricted' and (lock).id is not null)
 )
 select jsonb_build_object('total',(select count(*) from filtered),'items',coalesce((select jsonb_agg(jsonb_build_object(
   'user_id',f.id,'display_name',f.person->>'display_name','handle',f.person->>'handle','avatar_url',f.avatar_url,'role',f.role,
   'joined_at',f.created_at,'restriction',public.restriction_json(f.lock)) order by f.sort,f.id)
  from (select *,public.platform_fold(person->>'display_name') sort from filtered order by public.platform_fold(person->>'display_name'),id limit p_limit offset p_offset) f),'[]')) into result;
 return result;
end $$;

create function public.read_platform_account(p_target uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); person jsonb:=public.community_person(p_target); result jsonb;
begin
 select jsonb_build_object('user_id',p.id,'display_name',person->>'display_name','handle',person->>'handle','avatar_url',p.avatar_url,
  'role',public.platform_role_of(p.id),'joined_at',p.created_at,'is_me',p.id=me,
  'restriction',public.restriction_json(public.account_restriction(p.id)),
  'open_rooms',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.room_name) order by r.created_at) from public.rooms r
   where r.host_user_id=p.id and r.status='open' and r.competition_tournament_id is null),'[]'),
  'leads',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name)) from public.communities c where c.owner_id=p.id and c.deleted_at is null),'[]'),
  'deputies',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) order by c.name) from public.community_members m
   join public.communities c on c.id=m.community_id where m.user_id=p.id and m.role='admin' and c.deleted_at is null),'[]'),
  'tournaments',coalesce((select jsonb_agg(jsonb_build_object('id',t.id,'name',t.name) order by t.created_at) from public.competition_tournaments t
   where t.btc_id=p.id and t.state not in ('COMPLETED','CANCELLED')),'[]')) into result
 from public.profiles p join auth.users u on u.id=p.id where p.id=p_target and not coalesce(u.is_anonymous,false);
 if result is null then raise exception 'not_found'; end if;
 return result;
end $$;

-- Locks the target profile and rejects targets that may never be managed on the web.
create function public.platform_target(p_me uuid,p_target uuid) returns text
language plpgsql security definer set search_path=pg_catalog,public as $$
declare current_role_name text;
begin
 if p_target is null then raise exception 'invalid_input'; end if;
 if p_target=p_me then raise exception 'cannot_target_self'; end if;
 perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=p_target and not coalesce(u.is_anonymous,false) for update of p;
 if not found then raise exception 'not_found'; end if;
 current_role_name:=public.platform_role_of(p_target);
 if current_role_name='super_admin' then raise exception 'cannot_target_super_admin'; end if;
 return current_role_name;
end $$;

create function public.set_platform_role(p_target uuid,p_expected_role text,p_role text,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); previous text; label text;
begin
 if p_role is null or p_role not in ('user','admin') then raise exception 'invalid_input'; end if;
 previous:=public.platform_target(me,p_target);
 if previous is distinct from p_expected_role or previous=p_role then raise exception 'role_changed'; end if;
 if p_role='admin' and (public.account_restriction(p_target)).id is not null then raise exception 'target_restricted'; end if;
 perform public.assign_platform_role(p_target,p_role,'super_admin:'||me,why);
 label:=public.platform_name(p_target);
 perform public.platform_log(me,'acc',case p_role when 'admin' then 'Cấp quyền Admin cho ' else 'Thu quyền Admin của ' end||label,'account',p_target::text,
  case previous when 'admin' then 'Admin' else 'User' end,case p_role when 'admin' then 'Admin' else 'User' end,why);
 perform public.platform_notify(p_target,'role',case p_role when 'admin' then 'Bạn đã có quyền Admin' else 'Quyền Admin của bạn đã được thu lại' end,
  case p_role when 'admin' then 'Bạn tạo được phòng, cộng đồng và giải đấu.' else 'Lý do: '||why end,
  case p_role when 'admin' then '/rooms/new' end);
end $$;

create function public.restrict_account(p_target uuid,p_kind text,p_days integer,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); r public.account_restrictions; ends timestamptz;
begin
 if p_kind is null or p_kind not in ('mute','lock') or (p_kind='mute' and p_days is not null)
  or (p_days is not null and p_days not in (1,7,30)) then raise exception 'invalid_input'; end if;
 perform public.platform_target(me,p_target);
 if (public.account_restriction(p_target)).id is not null then raise exception 'already_restricted'; end if;
 update public.account_restrictions set lifted_at=until where user_id=p_target and lifted_at is null;
 ends:=statement_timestamp()+make_interval(days=>p_days);
 insert into public.account_restrictions(user_id,kind,days,reason,created_by,until) values(p_target,p_kind,p_days,why,me,ends) returning * into r;
 perform public.platform_log(me,'acc','Khóa tài khoản '||public.platform_name(p_target),'account',p_target::text,'Hoạt động',
  public.restriction_label(r)||coalesce(', tới '||to_char(ends at time zone 'Asia/Ho_Chi_Minh','DD/MM/YYYY HH24:MI'),''),why);
 perform public.platform_notify(p_target,'restriction',case p_kind when 'mute' then 'Bạn đang bị cấm đăng' else 'Tài khoản của bạn đang bị khóa' end,'Lý do: '||why);
end $$;

create function public.lift_restriction(p_target uuid,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); r public.account_restrictions;
begin
 if p_target is null then raise exception 'invalid_input'; end if;
 perform 1 from public.profiles where id=p_target for update;
 if not found then raise exception 'not_found'; end if;
 r:=public.account_restriction(p_target);
 if r.id is null then raise exception 'not_restricted'; end if;
 update public.account_restrictions set lifted_at=statement_timestamp(),lifted_by=me where id=r.id;
 perform public.platform_log(me,'acc','Mở khóa tài khoản '||public.platform_name(p_target),'account',p_target::text,public.restriction_label(r),'Hoạt động',why);
 perform public.platform_notify(p_target,'restriction','Tài khoản của bạn đã được mở lại');
end $$;

-- Role invites: only the token hash is stored; the plain token is returned once.
create function public.create_role_invite(p_email text,p_reason text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); mail text:=lower(btrim(coalesce(p_email,'')));
 token text; row_data public.platform_role_invites;
begin
 if length(mail)>254 or mail !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then raise exception 'invalid_email'; end if;
 perform pg_advisory_xact_lock(hashtextextended('platform-invite:'||mail,0));
 if exists(select from auth.users u where lower(u.email)=mail and public.platform_role_of(u.id)<>'user') then raise exception 'already_admin'; end if;
 update public.platform_role_invites set revoked_at=expires_at where email=mail and used_at is null and revoked_at is null and expires_at<=statement_timestamp();
 if exists(select from public.platform_role_invites where email=mail and used_at is null and revoked_at is null) then raise exception 'invite_exists'; end if;
 token:=encode(extensions.gen_random_bytes(32),'hex');
 insert into public.platform_role_invites(email,token_hash,reason,created_by,expires_at)
 values(mail,encode(extensions.digest(token,'sha256'),'hex'),why,me,statement_timestamp()+interval '7 days') returning * into row_data;
 perform public.platform_log(me,'acc','Tạo link cấp quyền Admin cho '||mail,'invite',row_data.id::text,null,null,why);
 return jsonb_build_object('id',row_data.id,'token',token,'expires_at',row_data.expires_at);
end $$;

create function public.list_role_invites() returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.require_super_admin();
 return coalesce((select jsonb_agg(jsonb_build_object('id',id,'email',email,'expires_at',expires_at,'created_at',created_at) order by created_at desc)
  from public.platform_role_invites where used_at is null and revoked_at is null and expires_at>statement_timestamp()),'[]');
end $$;

create function public.revoke_role_invite(p_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); mail text;
begin
 update public.platform_role_invites set revoked_at=statement_timestamp() where id=p_id and used_at is null and revoked_at is null returning email into mail;
 if mail is null then raise exception 'not_found'; end if;
 perform public.platform_log(me,'acc','Thu hồi link cấp quyền của '||mail,'invite',p_id::text,'Đang chờ nhận','Đã thu hồi');
end $$;

-- The link alone is not enough: the signed-in account must own the invited, verified email.
create function public.accept_role_invite(p_token text) returns void
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.community_require_uid(); i public.platform_role_invites; account auth.users;
begin
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' then raise exception 'invite_invalid'; end if;
 select * into i from public.platform_role_invites where token_hash=encode(extensions.digest(p_token,'sha256'),'hex') for update;
 if not found or i.revoked_at is not null or i.used_at is not null then raise exception 'invite_invalid'; end if;
 if i.expires_at<=statement_timestamp() then raise exception 'invite_expired'; end if;
 if public.platform_role_of(i.created_by)<>'super_admin' then raise exception 'invite_invalid'; end if;
 select * into account from auth.users where id=me;
 if lower(coalesce(account.email,''))<>i.email then raise exception 'invite_email_mismatch'; end if;
 if account.email_confirmed_at is null then raise exception 'invite_email_unverified'; end if;
 perform 1 from public.profiles where id=me for update;
 if not found then raise exception 'not_found'; end if;
 if public.platform_role_of(me)<>'user' then raise exception 'already_admin'; end if;
 if (public.account_restriction(me)).id is not null then raise exception 'account_restricted'; end if;
 update public.platform_role_invites set used_at=statement_timestamp(),used_by=me where id=i.id;
 perform public.assign_platform_role(me,'admin','super_admin:'||i.created_by,i.reason);
 perform public.platform_log(i.created_by,'acc',public.platform_name(me)||' nhận quyền Admin qua link','account',me::text,'User','Admin',i.reason);
 perform public.platform_notify(me,'role','Bạn đã có quyền Admin','Bạn tạo được phòng, cộng đồng và giải đấu.','/rooms/new');
end $$;

-- Automatic personal notice when a join request is approved.
create function public.notify_community_request() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.status='pending' and new.status='approved' then
  perform public.platform_notify(new.user_id,'community','Bạn đã được nhận vào '||(select name from public.communities where id=new.community_id),'','/communities/'||new.community_id);
 end if;
 return null;
end $$;
create trigger community_request_notice after update of status on public.community_requests for each row execute function public.notify_community_request();

-- read_platform_account and later parts use the CANCELLED state.
alter table public.competition_tournaments drop constraint competition_tournaments_state_check;
alter table public.competition_tournaments add constraint competition_tournaments_state_check
 check(state in ('DRAFT','REGISTRATION_OPEN','REGISTRATION_CLOSED','READY','IN_PROGRESS','COMPLETED','CANCELLED'));

do $$ declare p regprocedure; begin
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace and proname in (
  'platform_append_only','platform_role_of','require_super_admin','platform_reason','platform_name','platform_fold','platform_log','platform_notify',
  'account_restriction','restriction_label','restriction_json','maintenance_active','platform_write_guard','install_platform_write_guards',
  'guard_muted_author','platform_target','notify_community_request',
  'list_platform_accounts','read_platform_account','set_platform_role','restrict_account','lift_restriction',
  'create_role_invite','list_role_invites','revoke_role_invite','accept_role_invite') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
 end loop;
end $$;
grant execute on function public.list_platform_accounts(text,text,integer,integer),public.read_platform_account(uuid),
 public.set_platform_role(uuid,text,text,text),public.restrict_account(uuid,text,integer,text),public.lift_restriction(uuid,text),
 public.create_role_invite(text,text),public.list_role_invites(),public.revoke_role_invite(uuid),public.accept_role_invite(text) to authenticated;
select public.install_platform_write_guards();
notify pgrst,'reload schema';
commit;
