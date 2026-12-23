-- Platform admin, part 3 of 3: reports, community lock, room/tournament intervention, reassignment, announcements, inbox, overview.
-- Contract: docs/PLATFORM_ADMIN_CONTRACT.md. After 20261222_25, as postgres.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.commit_app_config(uuid,text,integer,jsonb,text,integer)') is null then raise exception 'Apply 20261222_25 first'; end if;
end $$;

alter table public.community_posts add column platform_hidden_at timestamptz;
alter table public.communities add column locked_at timestamptz,
 add column lock_reason text check(length(lock_reason)<=200),
 add constraint community_lock_pair check((locked_at is null)=(lock_reason is null));
alter table public.competition_tournaments add column cancelled_at timestamptz,
 add column cancel_reason text check(length(cancel_reason)<=200),
 add constraint competition_cancel_pair check((state='CANCELLED')=(cancelled_at is not null) and (cancelled_at is null)=(cancel_reason is null));

-- Posts keep community_post_reports; comments and whole Communities are reported here.
create table public.platform_reports(
 kind text not null check(kind in ('comment','community')),
 target_id uuid not null,
 user_id uuid not null references auth.users(id),
 reason text not null check(length(reason) between 1 and 200),
 created_at timestamptz not null default statement_timestamp(),
 dismissed_at timestamptz,
 primary key(kind,target_id,user_id)
);
create table public.announcements(
 id uuid primary key,
 title text not null check(length(title) between 1 and 80),
 body text not null check(length(body) between 1 and 300),
 level smallint not null check(level between 1 and 3),
 display text not null check(display in ('bar','bell','modal')),
 audience text not null check(audience in ('all','signed_in','admins','community')),
 community_id uuid references public.communities(id),
 starts_at timestamptz not null,
 ends_at timestamptz,
 link text check(length(link)<=300),
 dismissible boolean not null,
 version integer not null default 1,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp(),
 stopped_at timestamptz,
 check(display<>'modal' or level=3),
 check((audience='community')=(community_id is not null)),
 check(ends_at is null or ends_at>starts_at)
);
create index announcements_recent on public.announcements(starts_at desc);
create table public.announcement_reads(
 announcement_id uuid not null references public.announcements(id),
 user_id uuid not null references auth.users(id),
 read_at timestamptz not null default statement_timestamp(),
 primary key(announcement_id,user_id)
);
do $$ declare t text; begin
 foreach t in array array['platform_reports','announcements','announcement_reads'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 end loop;
end $$;

-- Content hidden by a Super Admin cannot be shown again by the Community's own managers.
create function public.guard_platform_hidden_post() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.platform_hidden_at is not null and new.deleted_at is null and new.status<>'hidden' and public.platform_role_of(auth.uid())<>'super_admin'
 then raise exception 'platform_hidden'; end if;
 return new;
end $$;
create trigger platform_hidden_post before update on public.community_posts for each row execute function public.guard_platform_hidden_post();

-- A locked Community is readable and can be left, nothing else. Tournaments already created keep running.
create function public.community_is_locked(p_id uuid) returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select exists(select from public.communities where id=p_id and locked_at is not null)
$$;
create function public.guard_locked_community() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
declare row_data jsonb:=to_jsonb(new); cid uuid;
begin
 if auth.uid() is null or public.platform_role_of(auth.uid())='super_admin' then return new; end if;
 cid:=case when tg_table_name='communities' then (row_data->>'id')::uuid
  when row_data ? 'community_id' then (row_data->>'community_id')::uuid
  when row_data ? 'post_id' then (select community_id from public.community_posts where id=(row_data->>'post_id')::uuid)
  else (select community_id from public.community_events where id=(row_data->>'event_id')::uuid) end;
 if public.community_is_locked(cid) then raise exception 'community_locked'; end if;
 return new;
end $$;
do $$ declare t text; begin
 foreach t in array array['community_members','community_requests','community_invites','community_posts','community_post_likes','community_comments',
  'community_events','community_rsvps','competition_tournaments','competition_team_requests','competition_teams'] loop
  execute format('create trigger community_locked before insert on public.%I for each row execute function public.guard_locked_community()',t);
 end loop;
end $$;
create trigger community_locked_edit before update on public.community_posts for each row when (new.deleted_at is null) execute function public.guard_locked_community();
create trigger community_locked_edit before update on public.community_events for each row execute function public.guard_locked_community();
create trigger community_locked_edit before update of role,tier on public.community_members for each row execute function public.guard_locked_community();
create trigger community_locked_edit before update on public.communities for each row
 when (new.name is distinct from old.name or new.description is distinct from old.description or new.rules is distinct from old.rules
  or new.join_mode is distinct from old.join_mode or new.moderated is distinct from old.moderated or new.deleted_at is distinct from old.deleted_at)
 execute function public.guard_locked_community();

-- CANCELLED is terminal for the tournament and everything under it.
create function public.guard_cancelled_tournament() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
declare tid uuid;
begin
 if tg_table_name='competition_tournaments' then
  if old.state='CANCELLED' then raise exception 'TOURNAMENT_CANCELLED'; end if;
  return new;
 end if;
 if tg_table_name='competition_lineups' then select competition_tournament_id into tid from public.rooms where id=new.room_id;
 elsif tg_table_name='rooms' then tid:=(to_jsonb(new)->>'competition_tournament_id')::uuid;
 else tid:=(to_jsonb(new)->>'tournament_id')::uuid; end if;
 if tid is not null and exists(select from public.competition_tournaments where id=tid and state='CANCELLED') then raise exception 'TOURNAMENT_CANCELLED'; end if;
 return new;
end $$;
create trigger tournament_cancelled before update on public.competition_tournaments for each row execute function public.guard_cancelled_tournament();
create trigger tournament_cancelled before insert or update on public.competition_registrations for each row execute function public.guard_cancelled_tournament();
create trigger tournament_cancelled before insert or update on public.competition_matches for each row execute function public.guard_cancelled_tournament();
create trigger tournament_cancelled before insert or update on public.competition_lineups for each row execute function public.guard_cancelled_tournament();
create trigger tournament_cancelled before insert on public.rooms for each row execute function public.guard_cancelled_tournament();

-- Reports from players.
create function public.report_content(p_kind text,p_id uuid,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_require_uid(); why text:=btrim(coalesce(p_reason,'')); cid uuid; author uuid;
begin
 if p_id is null or length(why) not between 1 and 200 then raise exception 'invalid_input'; end if;
 if p_kind='comment' then
  select p.community_id,c.author_id into cid,author from public.community_comments c join public.community_posts p on p.id=c.post_id
   join public.communities k on k.id=p.community_id
   where c.id=p_id and c.deleted_at is null and p.deleted_at is null and p.status='published' and k.deleted_at is null;
  if cid is null then raise exception 'not_found'; end if;
  if public.community_role(cid,me) is null then raise exception 'not_member'; end if;
 elsif p_kind='community' then
  select id,owner_id into cid,author from public.communities where id=p_id and deleted_at is null;
  if cid is null then raise exception 'not_found'; end if;
 else raise exception 'invalid_input'; end if;
 if author=me then raise exception 'cannot_report_self'; end if;
 perform pg_advisory_xact_lock(hashtextextended('platform-report:'||me,0));
 if not exists(select from public.platform_reports where kind=p_kind and target_id=p_id and user_id=me)
  and (select count(*) from public.platform_reports where user_id=me and created_at>statement_timestamp()-interval '1 day')>=20 then raise exception 'report_limit'; end if;
 insert into public.platform_reports(kind,target_id,user_id,reason) values(p_kind,p_id,me,why)
 on conflict(kind,target_id,user_id) do update set reason=excluded.reason,created_at=statement_timestamp(),dismissed_at=null;
end $$;

create function public.platform_report_rows() returns table(kind text,id uuid,author_id uuid,body text,community_id uuid,total bigint,reasons text[],last_at timestamptz)
language sql stable security definer set search_path=pg_catalog,public as $$
 select 'post',p.id,p.author_id,p.body,p.community_id,count(*),array_agg(distinct r.reason),max(r.created_at)
 from public.community_post_reports r join public.community_posts p on p.id=r.post_id join public.communities c on c.id=p.community_id
 where r.dismissed_at is null and p.deleted_at is null and p.status='published' and c.deleted_at is null group by p.id
 union all
 select 'comment',m.id,m.author_id,m.body,p.community_id,count(*),array_agg(distinct r.reason),max(r.created_at)
 from public.platform_reports r join public.community_comments m on m.id=r.target_id join public.community_posts p on p.id=m.post_id
 join public.communities c on c.id=p.community_id
 where r.kind='comment' and r.dismissed_at is null and m.deleted_at is null and p.deleted_at is null and p.status='published' and c.deleted_at is null group by m.id,p.community_id
 union all
 select 'community',c.id,c.owner_id,c.description,c.id,count(*),array_agg(distinct r.reason),max(r.created_at)
 from public.platform_reports r join public.communities c on c.id=r.target_id
 where r.kind='community' and r.dismissed_at is null and c.deleted_at is null and c.locked_at is null group by c.id
$$;

create function public.list_platform_reports() returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.require_super_admin();
 return coalesce((select jsonb_agg(jsonb_build_object('kind',r.kind,'id',r.id,'author_id',r.author_id,'author_name',public.platform_name(r.author_id),
  'author_role',public.platform_role_of(r.author_id),'author_restricted',(public.account_restriction(r.author_id)).id is not null,'text',r.body,
  'community_id',r.community_id,'community_name',(select name from public.communities where id=r.community_id),
  'count',r.total,'reasons',to_jsonb(r.reasons),'last_at',r.last_at) order by r.total desc,r.last_at desc)
  from (select * from public.platform_report_rows() order by total desc,last_at desc limit 100) r),'[]');
end $$;

create function public.list_platform_targets(p_kind text,p_query text default '',p_limit integer default 20,p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare q text:=btrim(public.platform_fold(p_query)); result jsonb;
begin
 perform public.require_super_admin();
 if p_kind is null or p_kind not in ('community','room','tournament') or p_limit is null or p_limit not between 1 and 50
  or p_offset is null or p_offset<0 or length(q)>80 then raise exception 'invalid_input'; end if;
 with targets as (
  select c.id,c.name,case when c.locked_at is null then 'ACTIVE' else 'LOCKED' end state,c.owner_id lead_id,null::text context,c.created_at,
   (select count(*) from public.community_members m where m.community_id=c.id) n,c.locked_at is not null closed
  from public.communities c where p_kind='community' and c.deleted_at is null
  union all
  select r.id,r.room_name,coalesce(r.phase_v2,'OPEN'),r.host_user_id,(select k.name from public.community_events e join public.communities k on k.id=e.community_id where e.id=r.community_event_id),r.created_at,
   (select count(*) from public.room_queue_entries e where e.room_id=r.id and e.status in ('waiting','selected')),false
  from public.rooms r where p_kind='room' and r.status='open' and r.competition_tournament_id is null
  union all
  select t.id,t.name,t.state,t.btc_id,(select k.name from public.communities k where k.id=t.community_id),t.created_at,
   (select count(*) from public.competition_registrations g where g.tournament_id=t.id and g.status='approved'),t.state='CANCELLED'
  from public.competition_tournaments t where p_kind='tournament' and t.state<>'COMPLETED'
 ), matched as (select * from targets where q='' or position(q in public.platform_fold(name))>0)
 select jsonb_build_object('total',(select count(*) from matched),'items',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'state',m.state,
   'count',m.n,'context',m.context,'lead_id',m.lead_id,'lead_name',public.platform_name(m.lead_id),
   'lead_locked',coalesce((public.account_restriction(m.lead_id)).kind='lock',false)) order by m.closed,m.created_at desc,m.id)
  from (select * from matched order by closed,created_at desc,id limit p_limit offset p_offset) m),'[]')) into result;
 return result;
end $$;

create function public.moderate_content(p_kind text,p_id uuid,p_op text,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); c public.communities; author uuid; body text; label text;
begin
 if p_id is null or p_kind is null or p_kind not in ('post','comment','community') or p_op is null or p_op not in ('hide','dismiss')
  or (p_kind='community' and p_op='hide') then raise exception 'invalid_input'; end if;
 perform public.competition_lock();
 select * into c from public.communities where id=case p_kind when 'community' then p_id
  when 'post' then (select community_id from public.community_posts where id=p_id)
  else (select p.community_id from public.community_comments m join public.community_posts p on p.id=m.post_id where m.id=p_id) end and deleted_at is null for update;
 if not found then raise exception 'not_found'; end if;
 label:=case p_kind when 'post' then 'bài viết' when 'comment' then 'bình luận' else 'cộng đồng' end;
 if p_kind='post' then select author_id,community_posts.body into author,body from public.community_posts where id=p_id and deleted_at is null and status='published' for update;
 elsif p_kind='comment' then select author_id,community_comments.body into author,body from public.community_comments where id=p_id and deleted_at is null for update;
 else author:=c.owner_id; body:=c.name; end if;
 if author is null then raise exception 'state_changed'; end if;
 if p_op='dismiss' and not exists(select from public.platform_report_rows() r where r.kind=p_kind and r.id=p_id) then raise exception 'state_changed'; end if;
 if p_op='hide' then
  if p_kind='post' then update public.community_posts set status='hidden',pinned=false,platform_hidden_at=statement_timestamp() where id=p_id;
  else update public.community_comments set deleted_at=statement_timestamp() where id=p_id; end if;
  perform public.platform_notify(author,'moderation',case p_kind when 'post' then 'Bài viết của bạn đã bị ẩn' else 'Bình luận của bạn đã bị ẩn' end,'Lý do: '||why,'/communities/'||c.id);
  if c.owner_id<>author then
   perform public.platform_notify(c.owner_id,'moderation','Một '||label||' trong '||c.name||' đã bị ẩn','Lý do: '||why,'/communities/'||c.id);
  end if;
 end if;
 if p_kind='post' then update public.community_post_reports set dismissed_at=statement_timestamp() where post_id=p_id and dismissed_at is null;
 else update public.platform_reports set dismissed_at=statement_timestamp() where kind=p_kind and target_id=p_id and dismissed_at is null; end if;
 update public.communities set version=version+1 where id=c.id;
 perform public.platform_log(me,'mod',case when p_op='hide' then 'Ẩn '||label||' của '||public.platform_name(author)||' ở '||c.name
   when p_kind='community' then 'Bỏ qua báo cáo cộng đồng '||c.name else 'Bỏ qua báo cáo '||label||' ở '||c.name end,
  p_kind,p_id::text,case when p_op='hide' then left(body,200) end,case when p_op='hide' then 'Đã ẩn' end,why);
end $$;

create function public.set_community_lock(p_id uuid,p_locked boolean,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); c public.communities; who uuid;
begin
 if p_id is null or p_locked is null then raise exception 'invalid_input'; end if;
 perform public.competition_lock();
 select * into c from public.communities where id=p_id and deleted_at is null for update;
 if not found then raise exception 'not_found'; end if;
 if (c.locked_at is not null)=p_locked then raise exception 'state_changed'; end if;
 update public.communities set locked_at=case when p_locked then statement_timestamp() end,lock_reason=case when p_locked then why end,version=version+1 where id=c.id;
 if p_locked then update public.platform_reports set dismissed_at=statement_timestamp() where kind='community' and target_id=c.id and dismissed_at is null; end if;
 for who in select user_id from public.community_members where community_id=c.id and role in ('owner','admin') loop
  perform public.platform_notify(who,'moderation',c.name||case when p_locked then ' đã bị khóa' else ' đã được mở lại' end,'Lý do: '||why,'/communities/'||c.id);
 end loop;
 perform public.platform_log(me,'mod',case when p_locked then 'Khóa cộng đồng ' else 'Mở lại cộng đồng ' end||c.name,'community',c.id::text,
  case when p_locked then 'Hoạt động' else 'Đã khóa' end,case when p_locked then 'Đã khóa' else 'Hoạt động' end,why);
end $$;
create function public.read_community_lock(p_id uuid) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
 select lock_reason from public.communities where id=p_id and deleted_at is null
$$;

-- Stops a Room from any phase. A running Game gets the same cancelled representation as cancel_game_v2.
create function public.platform_stop_room(p_room uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform 1 from public.rooms where id=p_room for update;
 update public.series_games set ended_at=statement_timestamp(),cancelled_at=statement_timestamp()
  where ended_at is null and series_id in (select id from public.room_series where room_id=p_room);
 update public.room_series set complete=true,aborted=true where room_id=p_room and not complete;
 update public.room_game_preparations set state='discarded' where room_id=p_room and state='draft';
 delete from public.room_current_players where room_id=p_room;
 delete from public.competition_lineups where room_id=p_room;
 update public.room_queue_entries set status='removed' where room_id=p_room and status in ('waiting','selected');
 update public.rooms set status='closed',closed_at=statement_timestamp(),phase_v2=case when lifecycle_contract_version=2 then 'CLOSED' else phase_v2 end,
  version=version+1 where id=p_room and status='open';
end $$;

create function public.close_room_as_platform(p_id uuid,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); r public.rooms; who uuid;
begin
 select * into r from public.rooms where id=p_id for update;
 if not found then raise exception 'not_found'; end if;
 if r.competition_tournament_id is not null then raise exception 'tournament_room'; end if;
 if r.status<>'open' then raise exception 'state_changed'; end if;
 for who in select distinct user_id from (select user_id from public.room_members where room_id=r.id and status='active' and user_id is not null union select r.host_user_id) m loop
  perform public.platform_notify(who,'moderation','Phòng '||r.room_name||' đã bị đóng','Lý do: '||why);
 end loop;
 perform public.platform_stop_room(r.id);
 perform public.platform_log(me,'mod','Đóng phòng '||r.room_name,'room',r.id::text,case when r.phase_v2='IN_GAME' then 'Đang đấu' else 'Đang mở' end,'Đã đóng',why);
end $$;

create function public.cancel_tournament_as_platform(p_id uuid,p_confirm_name text,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); t public.competition_tournaments; room uuid; who uuid;
begin
 perform public.competition_lock();
 select * into t from public.competition_tournaments where id=p_id for update;
 if not found then raise exception 'not_found'; end if;
 if t.state in ('COMPLETED','CANCELLED') then raise exception 'state_changed'; end if;
 if btrim(coalesce(p_confirm_name,''))<>btrim(t.name) then raise exception 'confirm_mismatch'; end if;
 for room in select id from public.rooms where competition_tournament_id=t.id and status='open' order by id loop perform public.platform_stop_room(room); end loop;
 update public.competition_tournaments set state='CANCELLED',cancelled_at=statement_timestamp(),cancel_reason=why,version=version+1 where id=t.id;
 for who in select distinct user_id from (select t.btc_id user_id union select c.captain_id from public.competition_registrations g
  join public.competition_teams c on c.id=g.team_id where g.tournament_id=t.id and g.status<>'rejected' and c.deleted_at is null) m loop
  perform public.platform_notify(who,'moderation','Giải '||t.name||' đã bị hủy','Lý do: '||why);
 end loop;
 perform public.platform_log(me,'mod','Hủy giải '||t.name,'tournament',t.id::text,'Đang chạy','Đã hủy',why);
end $$;

create function public.reassign_lead(p_kind text,p_id uuid,p_expected uuid,p_user uuid,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); c public.communities; t public.competition_tournaments; old_id uuid; label text; room uuid;
begin
 if p_kind is null or p_kind not in ('community','tournament') or p_id is null or p_user is null then raise exception 'invalid_input'; end if;
 -- SHARE serializes with a concurrent role change or restriction of the new lead.
 perform 1 from public.profiles where id=p_user for share;
 if not found or public.platform_role_of(p_user) not in ('admin','super_admin') or (public.account_restriction(p_user)).id is not null then raise exception 'lead_not_eligible'; end if;
 perform public.competition_lock();
 if p_kind='community' then
  perform pg_advisory_xact_lock(hashtextextended('community-owner:'||p_user::text,0));
  select * into c from public.communities where id=p_id and deleted_at is null for update;
  if not found then raise exception 'not_found'; end if;
  old_id:=c.owner_id; label:=c.name;
  if old_id is distinct from p_expected or old_id=p_user then raise exception 'state_changed'; end if;
  if exists(select from public.communities where owner_id=p_user and deleted_at is null) then raise exception 'already_owner'; end if;
  update public.community_members set role='member' where community_id=c.id and role='owner';
  insert into public.community_members(community_id,user_id,role) values(c.id,p_user,'owner')
   on conflict(community_id,user_id) do update set role='owner';
  update public.community_requests set status='approved',decided_at=statement_timestamp(),decided_by=me where community_id=c.id and user_id=p_user and status='pending';
  update public.community_invites set status='revoked',decided_at=statement_timestamp() where community_id=c.id and user_id=p_user and status='pending';
  update public.communities set owner_id=p_user,version=version+1 where id=c.id;
 else
  select * into t from public.competition_tournaments where id=p_id for update;
  if not found then raise exception 'not_found'; end if;
  old_id:=t.btc_id; label:=t.name;
  if old_id is distinct from p_expected or old_id=p_user or t.state in ('COMPLETED','CANCELLED') then raise exception 'state_changed'; end if;
  update public.competition_tournaments set btc_id=p_user,version=version+1 where id=t.id;
  for room in select id from public.rooms where competition_tournament_id=t.id and status='open' order by id for update loop
   update public.rooms set host_user_id=p_user,version=version+1 where id=room;
   insert into public.room_members(room_id,user_id,member_kind,display_name) values(room,p_user,'account',left(coalesce(public.platform_name(p_user),'BTC'),40))
    on conflict(room_id,user_id) do update set status='active',left_at=null;
  end loop;
 end if;
 perform public.platform_notify(p_user,'lead','Bạn phụ trách '||label,'Super Admin đã giao cho bạn. Lý do: '||why,case when p_kind='community' then '/communities/' else '/tournaments/' end||p_id);
 perform public.platform_notify(old_id,'lead','Bạn không còn phụ trách '||label,'Lý do: '||why);
 perform public.platform_log(me,'mod','Đổi người phụ trách '||label,p_kind,p_id::text,public.platform_name(old_id),public.platform_name(p_user),why);
end $$;

-- Announcements.
create function public.announcement_json(a public.announcements) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_build_object('id',a.id,'title',a.title,'body',a.body,'level',a.level,'display',a.display,'audience',a.audience,'community_id',a.community_id,
  'community_name',(select name from public.communities where id=a.community_id),'starts_at',a.starts_at,'ends_at',a.ends_at,'link',a.link,'dismissible',a.dismissible,'version',a.version,
  'state',case when a.stopped_at is not null or a.ends_at<=clock_timestamp() then 'ended' when a.starts_at>clock_timestamp() then 'scheduled' else 'live' end)
$$;
create function public.list_announcements() returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.require_super_admin();
 return coalesce((select jsonb_agg(public.announcement_json(a) order by a.starts_at desc,a.id)
  from (select * from public.announcements order by starts_at desc,id limit 100) a),'[]');
end $$;

create function public.save_announcement(p_id uuid,p_expected_version integer,p_value jsonb) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); a public.announcements; old public.announcements; now_at timestamptz:=statement_timestamp();
begin
 if p_id is null or p_expected_version is null or jsonb_typeof(p_value) is distinct from 'object' then raise exception 'invalid_input'; end if;
 begin
  a.title:=btrim(p_value->>'title'); a.body:=btrim(p_value->>'body'); a.level:=(p_value->>'level')::smallint; a.display:=p_value->>'display';
  a.audience:=p_value->>'audience'; a.community_id:=(p_value->>'community_id')::uuid; a.starts_at:=(p_value->>'starts_at')::timestamptz;
  a.ends_at:=(p_value->>'ends_at')::timestamptz; a.link:=nullif(btrim(p_value->>'link'),''); a.dismissible:=(p_value->>'dismissible')::boolean;
 exception when others then raise exception 'invalid_input'; end;
 -- A single leading slash only: "//host" and "/\host" leave the site.
 if a.link is not null and a.link !~ '^(/([^/\\\s][^\s]*)?|https://[^\s/]+\.[^\s]+)$' then raise exception 'invalid_link'; end if;
 if coalesce(length(a.title),0) not between 1 and 80 or coalesce(length(a.body),0) not between 1 and 300 or a.level is null or a.level not between 1 and 3
  or a.display is null or a.display not in ('bar','bell','modal') or (a.display='modal' and a.level<>3)
  or a.audience is null or a.audience not in ('all','signed_in','admins','community') or (a.audience='community')<>(a.community_id is not null)
  or a.starts_at is null or a.dismissible is null or length(a.link)>300 then raise exception 'invalid_input'; end if;
 if a.ends_at<=greatest(a.starts_at,now_at) then raise exception 'invalid_period'; end if;
 if a.community_id is not null and not exists(select from public.communities where id=a.community_id and deleted_at is null) then raise exception 'not_found'; end if;
 perform pg_advisory_xact_lock(hashtextextended('announcement:'||p_id::text,0));
 select * into old from public.announcements where id=p_id for update;
 if not found then
  if p_expected_version<>0 then raise exception 'not_found'; end if;
  insert into public.announcements(id,title,body,level,display,audience,community_id,starts_at,ends_at,link,dismissible,created_by)
  values(p_id,a.title,a.body,a.level,a.display,a.audience,a.community_id,a.starts_at,a.ends_at,a.link,a.dismissible,me);
 else
  if old.version<>p_expected_version then raise exception 'state_changed'; end if;
  if old.stopped_at is not null or old.ends_at<=now_at then raise exception 'announcement_ended'; end if;
  update public.announcements set title=a.title,body=a.body,level=a.level,display=a.display,audience=a.audience,community_id=a.community_id,
   starts_at=a.starts_at,ends_at=a.ends_at,link=a.link,dismissible=a.dismissible,version=version+1 where id=p_id;
 end if;
 perform public.platform_log(me,'ann',case when old.id is not null then 'Sửa' when a.starts_at>now_at then 'Hẹn giờ' else 'Đăng' end||' thông báo “'||a.title||'”',
  'announcement',p_id::text,old.title,case when old.id is not null then a.title end);
end $$;
create function public.stop_announcement(p_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); a public.announcements;
begin
 select * into a from public.announcements where id=p_id for update;
 if not found then raise exception 'not_found'; end if;
 if a.stopped_at is not null or a.ends_at<=statement_timestamp() then raise exception 'announcement_ended'; end if;
 update public.announcements set stopped_at=statement_timestamp(),version=version+1 where id=p_id;
 perform public.platform_log(me,'ann','Dừng thông báo “'||a.title||'”','announcement',p_id::text,case when a.starts_at>statement_timestamp() then 'Đã hẹn giờ' else 'Đang hiện' end,'Đã kết thúc');
end $$;

-- What the caller should see right now. Guests get public announcements and maintenance only.
create function public.read_app_inbox() returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 with caller as (select public.community_uid() id),
 visible as (
  select a.* from public.announcements a,caller where a.stopped_at is null and a.starts_at<=clock_timestamp()
   and coalesce(a.ends_at,clock_timestamp())>clock_timestamp()-interval '30 days'
   and (a.audience='all' or caller.id is not null and (a.audience='signed_in'
    or a.audience='admins' and public.platform_role_of(caller.id)<>'user'
    or a.audience='community' and public.community_role(a.community_id,caller.id) is not null))
  order by a.starts_at desc,a.id limit 30
 )
 select jsonb_build_object('now',clock_timestamp(),
  'maintenance',(select jsonb_build_object('starts_at',m.starts_at,'minutes',m.minutes) from public.app_maintenance m),
  'restriction',(select public.restriction_json(public.account_restriction(id)) from caller),
  'announcements',coalesce((select jsonb_agg(public.announcement_json(v::public.announcements)||jsonb_build_object('read',
    exists(select from public.announcement_reads r,caller where r.announcement_id=v.id and r.user_id=caller.id)) order by v.starts_at desc,v.id) from visible v),'[]'),
  'notifications',coalesce((select jsonb_agg(jsonb_build_object('id',n.id,'kind',n.kind,'title',n.title,'body',n.body,'link',n.link,'created_at',n.created_at,'read',n.read_at is not null) order by n.id desc)
   from (select n.* from public.platform_notifications n,caller where n.user_id=caller.id order by n.id desc limit 30) n),'[]'))
$$;
create function public.mark_inbox_read(p_announcements uuid[],p_notifications bigint[]) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.community_require_uid();
begin
 if cardinality(coalesce(p_announcements,'{}'))>50 or cardinality(coalesce(p_notifications,'{}'))>50 then raise exception 'invalid_input'; end if;
 insert into public.announcement_reads(announcement_id,user_id)
 select a.id,me from public.announcements a where a.id=any(p_announcements) on conflict do nothing;
 update public.platform_notifications set read_at=statement_timestamp() where user_id=me and id=any(p_notifications) and read_at is null;
end $$;

create function public.list_admin_audit(p_query text default '',p_area text default 'all',p_limit integer default 30,p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare q text:=btrim(public.platform_fold(p_query)); result jsonb;
begin
 perform public.require_super_admin();
 if p_area is null or p_area not in ('all','acc','mod','ann','cat','ui','set') or p_limit is null or p_limit not between 1 and 50
  or p_offset is null or p_offset<0 or length(q)>80 then raise exception 'invalid_input'; end if;
 with entries as (
  select 'a'||a.id id,a.at,public.platform_name(a.actor_id) actor_name,a.area,a.summary,a.before_value,a.after_value,a.changes,a.reason from public.admin_audit a
  union all
  -- Role changes made by an operator in the SQL Editor predate or bypass this page; show them too.
  select 'r'||r.id,r.changed_at,r.operator_reference,'acc','Đổi quyền của '||public.platform_name(r.target_user_id)||' trong database',
   case r.old_role when 'admin' then 'Super Admin' when 'organizer' then 'Admin' else 'User' end,
   case r.new_role when 'admin' then 'Super Admin' when 'organizer' then 'Admin' else 'User' end,'[]'::jsonb,r.reason
  from public.platform_role_audit r where r.operator_reference not like 'super\_admin:%'
 ), matched as (
  select * from entries where (p_area='all' or area=p_area)
   and (q='' or position(q in public.platform_fold(concat_ws(' ',summary,actor_name,reason)))>0)
 )
 select jsonb_build_object('total',(select count(*) from matched),'items',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'at',m.at,'actor_name',m.actor_name,'area',m.area,
   'summary',m.summary,'before',m.before_value,'after',m.after_value,'changes',m.changes,'reason',m.reason) order by m.at desc,m.id desc)
  from (select * from matched order by at desc,id desc limit p_limit offset p_offset) m),'[]')) into result;
 return result;
end $$;

create function public.read_platform_overview() returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.require_super_admin();
 return jsonb_build_object(
  'counts',jsonb_build_object(
   'accounts',(select count(*) from public.profiles p join auth.users u on u.id=p.id where not coalesce(u.is_anonymous,false)),
   'admins',(select count(*) from public.profiles where role='organizer' and role_approved_at is not null),
   'communities',(select count(*) from public.communities where deleted_at is null and locked_at is null),
   'rooms',(select count(*) from public.rooms where status='open'),
   'tournaments',(select count(*) from public.competition_tournaments where state not in ('DRAFT','COMPLETED','CANCELLED'))),
  'reports',(select count(*) from public.platform_report_rows()),
  'orphans',coalesce((select jsonb_agg(x order by x->>'name') from (
   select jsonb_build_object('kind','community','id',c.id,'name',c.name,'lead_name',public.platform_name(c.owner_id)) x from public.communities c
    where c.deleted_at is null and c.locked_at is null and (public.account_restriction(c.owner_id)).kind='lock'
   union all
   select jsonb_build_object('kind','tournament','id',t.id,'name',t.name,'lead_name',public.platform_name(t.btc_id)) from public.competition_tournaments t
    where t.state not in ('COMPLETED','CANCELLED') and (public.account_restriction(t.btc_id)).kind='lock') o),'[]'),
  'announcements',coalesce((select jsonb_agg(a.title order by a.starts_at desc) from public.announcements a
   where a.stopped_at is null and a.starts_at<=clock_timestamp() and (a.ends_at is null or a.ends_at>clock_timestamp())),'[]'),
  'maintenance',(select jsonb_build_object('starts_at',m.starts_at,'minutes',m.minutes) from public.app_maintenance m),
  'versions',(select jsonb_object_agg(key,version) from public.app_settings));
end $$;

do $$ declare p regprocedure; begin
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace and proname in (
  'guard_platform_hidden_post','community_is_locked','guard_locked_community','guard_cancelled_tournament','report_content','platform_report_rows',
  'list_platform_reports','list_platform_targets','moderate_content','set_community_lock','read_community_lock','platform_stop_room','close_room_as_platform',
  'cancel_tournament_as_platform','reassign_lead','announcement_json','list_announcements','save_announcement','stop_announcement','read_app_inbox',
  'mark_inbox_read','list_admin_audit','read_platform_overview') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
 end loop;
end $$;
grant execute on function public.report_content(text,uuid,text),public.list_platform_reports(),public.list_platform_targets(text,text,integer,integer),
 public.moderate_content(text,uuid,text,text),public.set_community_lock(uuid,boolean,text),public.close_room_as_platform(uuid,text),
 public.cancel_tournament_as_platform(uuid,text,text),public.reassign_lead(text,uuid,uuid,uuid,text),public.list_announcements(),
 public.save_announcement(uuid,integer,jsonb),public.stop_announcement(uuid),public.mark_inbox_read(uuid[],bigint[]),
 public.list_admin_audit(text,text,integer,integer),public.read_platform_overview() to authenticated;
grant execute on function public.read_app_inbox(),public.read_community_lock(uuid) to anon,authenticated;
select public.install_platform_write_guards();
notify pgrst,'reload schema';
commit;
