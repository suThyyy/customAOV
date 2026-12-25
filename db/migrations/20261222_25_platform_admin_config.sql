-- Platform admin, part 2 of 3: versioned configuration, feature switches, limits, maintenance commands, assets.
-- Contract: docs/PLATFORM_ADMIN_CONTRACT.md. After 20261222_24, as postgres.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.require_super_admin()') is null then raise exception 'Apply 20261222_24 first'; end if;
end $$;

create table public.app_settings(
 key text primary key check(key in ('settings','catalog','ui','gamedata')),
 value jsonb not null,
 version integer not null check(version>=1),
 updated_at timestamptz not null default statement_timestamp()
);
create table public.app_setting_revisions(
 key text not null references public.app_settings(key),
 version integer not null,
 value jsonb not null,
 note text not null,
 actor_id uuid references auth.users(id),
 created_at timestamptz not null default statement_timestamp(),
 primary key(key,version)
);
create trigger app_setting_revisions_row before update or delete on public.app_setting_revisions for each row execute function public.platform_append_only();
create trigger app_setting_revisions_truncate before truncate on public.app_setting_revisions for each statement execute function public.platform_append_only();
-- Uploaded logos. Immutable, so a rollback always finds the image it refers to.
create table public.app_assets(
 id uuid primary key default gen_random_uuid(),
 mime text not null check(mime in ('image/png','image/webp')),
 content bytea not null check(length(content) between 1 and 1048576),
 sha256 text not null unique,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default statement_timestamp()
);
create trigger app_assets_row before update or delete on public.app_assets for each row execute function public.platform_append_only();
-- The catalogue shipped with the code; series_hero_catalog becomes "base + added - hidden".
create table public.series_hero_base(hero text primary key);
insert into public.series_hero_base select hero from public.series_hero_catalog;

do $$ declare t text; begin
 foreach t in array array['app_settings','app_setting_revisions','app_assets','series_hero_base'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 end loop;
end $$;

insert into public.app_settings(key,value,version) values
('settings','{"reg":true,"quick":true,"room":true,"comm":true,"cup":true,"se":true,"de":true,"gk":true,"obs":true,"open":5,"early":15,"uid":30,"post":2000}',1),
('catalog','{"ranks":{"dong-iii":1,"dong-ii":2,"dong-i":3,"bac-iii":4,"bac-ii":5,"bac-i":6,"vang-iv":7,"vang-iii":8,"vang-ii":9,"vang-i":10,"bach-kim-v":11,"bach-kim-iv":12,"bach-kim-iii":13,"bach-kim-ii":14,"bach-kim-i":15,"kim-cuong-v":16,"kim-cuong-iv":17,"kim-cuong-iii":18,"kim-cuong-ii":19,"kim-cuong-i":20,"tinh-anh-v":21,"tinh-anh-iv":22,"tinh-anh-iii":23,"tinh-anh-ii":24,"tinh-anh-i":25,"cao-thu":28,"dai-cao-thu-iv":30,"dai-cao-thu-iii":32,"dai-cao-thu-ii":34,"dai-cao-thu-i":36,"chien-tuong":40,"chien-than":45},"tiers":{"1":8,"2":4,"3":2,"4":1,"5":0.5},"off":[],"add":[]}',1),
('ui','{"preset":"tq","accent":"#f7c974","logo":"","title":"Lập đội chơi","gold":"Custom Liên Quân","desc":"Chia đội 5v5, tìm phòng và tham gia giải đấu cộng đồng.","cta":"Chia đội ngay","blocks":["feat","how","rooms","comm"],"hide":[],"art":{},"foot":"Nền tảng hỗ trợ chơi custom Liên Quân: vào phòng, chia đội công bằng và tham gia giải đấu cộng đồng.","discord":"","facebook":"","youtube":"","evOn":false,"evFrom":"2027-02-03","evTo":"2027-02-14"}',1),
('gamedata','{"items":[],"runes":[],"badges":[],"spells":[]}',1);
insert into public.app_setting_revisions(key,version,value,note) select key,1,value,'Giá trị mặc định trong code' from public.app_settings;

-- Validation. Every failure is invalid_config with the reason in DETAIL.
create function public.config_fail(p_detail text) returns void
language plpgsql set search_path=pg_catalog as $$
begin raise exception 'invalid_config' using detail=p_detail; end $$;

create function public.config_keys(p jsonb,p_keys text[]) returns void
language plpgsql set search_path=pg_catalog,public as $$
begin
 if jsonb_typeof(p) is distinct from 'object' then perform public.config_fail('object'); end if;
 if (select coalesce(array_agg(k order by k collate "C"),'{}') from jsonb_object_keys(p) k)
  is distinct from (select array_agg(k order by k collate "C") from unnest(p_keys) k) then perform public.config_fail('keys'); end if;
end $$;

create function public.config_number(p jsonb,p_key text,p_min numeric,p_max numeric,p_step numeric) returns numeric
language plpgsql set search_path=pg_catalog,public as $$
declare n numeric;
begin
 if jsonb_typeof(p->p_key) is distinct from 'number' then perform public.config_fail(p_key); end if;
 n:=(p->>p_key)::numeric;
 if n<p_min or n>p_max or mod(n,p_step)<>0 then perform public.config_fail(p_key); end if;
 return n;
end $$;

create function public.config_text(p jsonb,p_key text,p_min integer,p_max integer) returns text
language plpgsql set search_path=pg_catalog,public as $$
declare v text:=p->>p_key;
begin
 if jsonb_typeof(p->p_key) is distinct from 'string' or length(btrim(v)) not between p_min and p_max or length(v)>p_max then perform public.config_fail(p_key); end if;
 return v;
end $$;

create function public.color_luminance(p_hex text) returns numeric
language sql immutable strict set search_path=pg_catalog as $$
 select sum(w*case when c<=0.04045 then c/12.92 else power((c+0.055)/1.055,2.4) end)
 from (select weight w,(('x'||lpad(substr(p_hex,pos,2),8,'0'))::bit(32)::integer)/255.0 c
  from (values (0.2126,2),(0.7152,4),(0.0722,6)) channel(weight,pos)) channels
$$;
create function public.color_contrast(p_a text,p_b text) returns numeric
language sql immutable strict set search_path=pg_catalog,public as $$
 select (greatest(a,b)+0.05)/(least(a,b)+0.05) from (select public.color_luminance(p_a) a,public.color_luminance(p_b) b) x
$$;

create function public.check_app_config(p_key text,p jsonb) returns void
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare k text; n numeric; previous numeric; item jsonb; page_bg text; card_bg text; ink text; day_from date; day_to date; visible integer;
 ranks constant text[]:=array['dong-iii','dong-ii','dong-i','bac-iii','bac-ii','bac-i','vang-iv','vang-iii','vang-ii','vang-i','bach-kim-v','bach-kim-iv',
  'bach-kim-iii','bach-kim-ii','bach-kim-i','kim-cuong-v','kim-cuong-iv','kim-cuong-iii','kim-cuong-ii','kim-cuong-i','tinh-anh-v','tinh-anh-iv',
  'tinh-anh-iii','tinh-anh-ii','tinh-anh-i','cao-thu','dai-cao-thu-iv','dai-cao-thu-iii','dai-cao-thu-ii','dai-cao-thu-i','chien-tuong','chien-than'];
begin
 if p is null or octet_length(p::text)>400000 then perform public.config_fail('size'); end if;
 if p_key='settings' then
  perform public.config_keys(p,array['reg','quick','room','comm','cup','se','de','gk','obs','open','early','uid','post']);
  foreach k in array array['reg','quick','room','comm','cup','se','de','gk','obs'] loop
   if jsonb_typeof(p->k) is distinct from 'boolean' then perform public.config_fail(k); end if;
  end loop;
  perform public.config_number(p,'open',1,20,1),public.config_number(p,'early',5,60,1),
   public.config_number(p,'uid',7,90,1),public.config_number(p,'post',200,2000,1);

 elsif p_key='catalog' then
  perform public.config_keys(p,array['ranks','tiers','off','add']);
  perform public.config_keys(p->'ranks',ranks);
  perform public.config_keys(p->'tiers',array['1','2','3','4','5']);
  -- Lineups reject a score of 0, so 0.5 is the lowest usable value.
  previous:=0;
  foreach k in array ranks loop
   n:=public.config_number(p->'ranks',k,0.5,100,0.5);
   if n<previous then perform public.config_fail(k); end if;
   previous:=n;
  end loop;
  previous:=100;
  foreach k in array array['1','2','3','4','5'] loop
   n:=public.config_number(p->'tiers',k,0.5,100,0.5);
   if n>previous then perform public.config_fail('tier-'||k); end if;
   previous:=n;
  end loop;
  if jsonb_typeof(p->'add') is distinct from 'array' or jsonb_typeof(p->'off') is distinct from 'array'
   or jsonb_array_length(p->'add')>100 then perform public.config_fail('heroes'); end if;
  for item in select * from jsonb_array_elements(p->'add') loop
   perform public.config_keys(item,array['name','role']);
   if public.config_text(item,'name',1,40)<>btrim(item->>'name') then perform public.config_fail('hero-name'); end if;
   if coalesce(item->>'role','') not in ('Sát thủ','Pháp sư','Trợ thủ','Đấu sĩ','Đỡ đòn','Xạ thủ') then perform public.config_fail('hero-role'); end if;
  end loop;
  if exists(select from (select hero from public.series_hero_base union all select x->>'name' from jsonb_array_elements(p->'add') x) h
   group by public.platform_fold(hero) having count(*)>1) then perform public.config_fail('hero-duplicate'); end if;
  if exists(select from jsonb_array_elements(p->'off') x where jsonb_typeof(x)<>'string')
   or (select count(*)<>count(distinct x) from jsonb_array_elements_text(p->'off') x)
   or exists(select from jsonb_array_elements_text(p->'off') x where x not in
    (select hero from public.series_hero_base union all select a->>'name' from jsonb_array_elements(p->'add') a)) then perform public.config_fail('hero-hidden'); end if;
  -- Automatic assignment needs a real choice for both teams.
  visible:=(select count(*) from public.series_hero_base)+jsonb_array_length(p->'add')-jsonb_array_length(p->'off');
  if visible<10 then perform public.config_fail('hero-minimum'); end if;

 elsif p_key='ui' then
  perform public.config_keys(p,array['preset','accent','logo','title','gold','desc','cta','blocks','hide','art','foot','discord','facebook','youtube','evOn','evFrom','evTo']);
  select x.bg,x.card into page_bg,card_bg from (values ('tq','#071324','#102540'),('nd','#120f26','#1d1a3a'),('bt','#09171f','#112833'),('tet','#260a10','#3b131b')) x(id,bg,card)
   where x.id=p->>'preset';
  if page_bg is null then perform public.config_fail('preset'); end if;
  if jsonb_typeof(p->'accent') is distinct from 'string' or p->>'accent' !~ '^#[0-9a-f]{6}$' then perform public.config_fail('accent'); end if;
  ink:=case when public.color_contrast(p->>'accent',page_bg)>=public.color_contrast(p->>'accent','#ffffff') then page_bg else '#ffffff' end;
  if least(public.color_contrast(p->>'accent',page_bg),public.color_contrast(p->>'accent',card_bg),public.color_contrast(p->>'accent',ink))<4.5
  then perform public.config_fail('contrast'); end if;
  if jsonb_typeof(p->'logo') is distinct from 'string' or (p->>'logo'<>'' and not exists(select from public.app_assets where id::text=p->>'logo'))
  then perform public.config_fail('logo'); end if;
  perform public.config_text(p,'title',1,40),public.config_text(p,'gold',0,40),public.config_text(p,'desc',0,160),
   public.config_text(p,'cta',1,24),public.config_text(p,'foot',0,200);
  foreach k in array array['discord','facebook','youtube'] loop
   if public.config_text(p,k,0,200)<>'' and p->>k !~ '^https://[^\s/]+\.[^\s]+$' then perform public.config_fail(k); end if;
  end loop;
  foreach k in array array['blocks','hide'] loop
   if jsonb_typeof(p->k) is distinct from 'array' or exists(select from jsonb_array_elements(p->k) x where x not in ('"feat"','"how"','"rooms"','"comm"'))
    or (select count(*)<>count(distinct x) from jsonb_array_elements(p->k) x) then perform public.config_fail(k); end if;
  end loop;
  if jsonb_array_length(p->'blocks')<>4 then perform public.config_fail('blocks'); end if;
  if jsonb_typeof(p->'art') is distinct from 'object' then perform public.config_fail('art'); end if;
  if exists(select from jsonb_each(p->'art') a where a.key not in ('landing','rooms','quick-team','room-create','tournaments','tournament-create','communities','profile','about','obs-wait')
   or jsonb_typeof(a.value)<>'string' or a.value#>>'{}' !~ '^[0-9]{2}-[A-Za-z-]{1,40}/[0-9]{2}-[A-Za-z0-9-]{1,80}\.(jpg|png|webp)$') then perform public.config_fail('art'); end if;
  if jsonb_typeof(p->'evOn') is distinct from 'boolean' then perform public.config_fail('evOn'); end if;
  foreach k in array array['evFrom','evTo'] loop
   if jsonb_typeof(p->k) is distinct from 'string' or p->>k !~ '^\d{4}-\d{2}-\d{2}$' then perform public.config_fail('event-dates'); end if;
  end loop;
  begin
   day_from:=(p->>'evFrom')::date; day_to:=(p->>'evTo')::date;
  exception when datetime_field_overflow or invalid_datetime_format then perform public.config_fail('event-dates');
  end;
  if day_from>day_to then perform public.config_fail('event-dates'); end if;

 elsif p_key='gamedata' then
  -- Overrides and additions on top of the files in the code; an id is never removed here.
  perform public.config_keys(p,array['items','runes','badges','spells']);
  foreach k in array array['items','runes','badges','spells'] loop
   if jsonb_typeof(p->k) is distinct from 'array' or jsonb_array_length(p->k)>500 then perform public.config_fail(k); end if;
   for item in select * from jsonb_array_elements(p->k) loop
    if jsonb_typeof(item) is distinct from 'object' or coalesce(item->>'id','') !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(item->>'id')>80
     or coalesce(length(btrim(item->>'name')),0) not between 1 and 80 or coalesce(length(item->>'description'),0)>2000 then perform public.config_fail(k); end if;
   end loop;
   if (select count(*)<>count(distinct x->>'id') from jsonb_array_elements(p->k) x) then perform public.config_fail(k); end if;
  end loop;
 else raise exception 'invalid_input';
 end if;
end $$;

-- Changed leaves as [{path,from,to}]; arrays compare as a whole.
create function public.config_diff(p_from jsonb,p_to jsonb,p_path text default '') returns jsonb
language plpgsql immutable set search_path=pg_catalog,public as $$
declare k text; result jsonb:='[]'; here text;
begin
 if p_from is not distinct from p_to then return result; end if;
 if jsonb_typeof(p_from) is distinct from 'object' or jsonb_typeof(p_to) is distinct from 'object' then
  return jsonb_build_array(jsonb_build_object('path',p_path,'from',p_from,'to',p_to));
 end if;
 for k in select key from (select jsonb_object_keys(p_from) key union select jsonb_object_keys(p_to)) keys order by key collate "C" loop
  here:=case when p_path='' then k else p_path||'.'||k end;
  result:=result||public.config_diff(p_from->k,p_to->k,here);
 end loop;
 return result;
end $$;

create function public.commit_app_config(p_me uuid,p_key text,p_expected integer,p_value jsonb,p_reason text,p_rollback integer) returns integer
language plpgsql security definer set search_path=pg_catalog,public as $$
declare s public.app_settings; changes jsonb; next_version integer; label text;
begin
 label:=case p_key when 'settings' then 'cài đặt' when 'catalog' then 'danh mục' when 'ui' then 'giao diện' when 'gamedata' then 'trang bị, ngọc, phép' end;
 if label is null then raise exception 'invalid_input'; end if;
 select * into strict s from public.app_settings where key=p_key for update;
 if s.version is distinct from p_expected then raise exception 'config_changed'; end if;
 if p_rollback is not null then
  select value into p_value from public.app_setting_revisions where key=p_key and version=p_rollback;
  if not found then raise exception 'not_found'; end if;
 end if;
 perform public.check_app_config(p_key,p_value);
 changes:=public.config_diff(s.value,p_value);
 if changes='[]' then raise exception 'no_change'; end if;
 next_version:=s.version+1;
 update public.app_settings set value=p_value,version=next_version,updated_at=statement_timestamp() where key=p_key;
 insert into public.app_setting_revisions(key,version,value,note,actor_id) values(p_key,next_version,p_value,p_reason,p_me);
 if p_key='catalog' then
  delete from public.series_hero_catalog c where not exists(select from
   (select hero from public.series_hero_base union all select a->>'name' from jsonb_array_elements(p_value->'add') a) h
   where h.hero=c.hero and h.hero not in (select jsonb_array_elements_text(p_value->'off')));
  insert into public.series_hero_catalog(hero) select hero from
   (select hero from public.series_hero_base union all select a->>'name' from jsonb_array_elements(p_value->'add') a) h
   where hero not in (select jsonb_array_elements_text(p_value->'off')) on conflict do nothing;
 end if;
 perform public.platform_log(p_me,case p_key when 'settings' then 'set' when 'ui' then 'ui' else 'cat' end,
  case when p_rollback is null then 'Áp dụng '||jsonb_array_length(changes)||' thay đổi '||label else 'Quay lại phiên bản '||p_rollback||' của '||label end,
  'config',p_key,'Phiên bản '||s.version,'Phiên bản '||next_version,p_reason,
  -- Whole game-data lists would bloat the journal; the revision table keeps them.
  case when p_key='gamedata' then '[]'::jsonb else changes end);
 return next_version;
end $$;

create function public.apply_app_config(p_key text,p_expected_version integer,p_value jsonb,p_reason text) returns integer
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin();
begin
 return public.commit_app_config(me,p_key,p_expected_version,p_value,public.platform_reason(p_reason),null);
end $$;
create function public.rollback_app_config(p_key text,p_expected_version integer,p_to integer,p_reason text) returns integer
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin();
begin
 if p_to is null then raise exception 'invalid_input'; end if;
 return public.commit_app_config(me,p_key,p_expected_version,null,public.platform_reason(p_reason),p_to);
end $$;
create function public.read_app_config_admin(p_key text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare result jsonb;
begin
 perform public.require_super_admin();
 select jsonb_build_object('key',s.key,'value',s.value,'version',s.version,'revisions',(select jsonb_agg(jsonb_build_object('version',r.version,'value',r.value,
   'note',r.note,'actor_name',case when r.actor_id is null then 'Hệ thống' else public.platform_name(r.actor_id) end,'created_at',r.created_at) order by r.version desc)
  from (select * from public.app_setting_revisions where key=s.key order by version desc limit 20) r)) into result
 from public.app_settings s where s.key=p_key;
 if result is null then raise exception 'not_found'; end if;
 return result;
end $$;
-- Public by design: the web needs it before sign-in. Contains no account data.
create function public.read_app_config() returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_object_agg(key,jsonb_build_object('version',version,'value',value)) from public.app_settings where key<>'gamedata'
$$;

create function public.upload_app_asset(p_mime text,p_base64 text) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare me uuid:=public.require_super_admin(); body bytea; hash text; result uuid;
begin
 if p_base64 is null or length(p_base64)>1400000 then raise exception 'invalid_image'; end if;
 begin body:=decode(p_base64,'base64'); exception when others then raise exception 'invalid_image'; end;
 if length(body) not between 16 and 1048576 or not coalesce(
  (p_mime='image/png' and substring(body from 1 for 8)='\x89504e470d0a1a0a'::bytea) or
  (p_mime='image/webp' and substring(body from 1 for 4)='\x52494646'::bytea and substring(body from 9 for 4)='\x57454250'::bytea),false)
 then raise exception 'invalid_image'; end if;
 hash:=encode(extensions.digest(body,'sha256'),'hex');
 insert into public.app_assets(mime,content,sha256,created_by) values(p_mime,body,hash,me) on conflict(sha256) do nothing returning id into result;
 if result is null then select id into strict result from public.app_assets where sha256=hash; end if;
 return result;
end $$;
create function public.read_app_asset(p_id uuid) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select jsonb_build_object('mime',mime,'base64',translate(encode(content,'base64'),E'\n','')) from public.app_assets where id=p_id
$$;

-- Runtime readers used by the triggers and functions below.
create function public.platform_feature(p_key text) returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select coalesce((select (value->>p_key)::boolean from public.app_settings where key='settings'),true)
$$;
create function public.platform_limit(p_key text) returns integer
language sql stable security definer set search_path=pg_catalog,public as $$
 select (value->>p_key)::integer from public.app_settings where key='settings'
$$;

-- Switches stop new things only; whatever is already running continues.
create function public.guard_room_feature() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if new.community_event_id is not null or new.competition_tournament_id is not null then return new; end if;
 if not public.platform_feature('room') then raise exception 'feature_off'; end if;
 perform pg_advisory_xact_lock(hashtextextended('platform-room-host:'||new.host_user_id,0));
 if (select count(*) from public.rooms where host_user_id=new.host_user_id and status='open'
  and community_event_id is null and competition_tournament_id is null)>=public.platform_limit('open') then raise exception 'room_limit'; end if;
 return new;
end $$;
create trigger platform_room_feature before insert on public.rooms for each row execute function public.guard_room_feature();
create function public.guard_community_feature() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if not public.platform_feature('comm') then raise exception 'feature_off'; end if;
 return new;
end $$;
create trigger platform_community_feature before insert on public.communities for each row execute function public.guard_community_feature();
create function public.guard_tournament_feature() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if tg_op='INSERT' and not public.platform_feature('cup') then raise exception 'feature_off'; end if;
 if (tg_op='INSERT' or new.format is distinct from old.format)
  and not public.platform_feature(case new.format when 'SE' then 'se' when 'DE' then 'de' else 'gk' end) then raise exception 'format_off'; end if;
 return new;
end $$;
create trigger platform_tournament_feature before insert or update of format on public.competition_tournaments for each row execute function public.guard_tournament_feature();
create function public.guard_broadcast_feature() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if new.frame is not null and not public.platform_feature('obs') then raise exception 'feature_off'; end if;
 return new;
end $$;
create trigger platform_broadcast_feature before insert or update on public.room_broadcasts for each row execute function public.guard_broadcast_feature();
create or replace function public.read_broadcast(p_link uuid) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
 select case when public.platform_feature('obs') then frame end from public.room_broadcasts where link=p_link
$$;
create function public.guard_post_length() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if length(new.body)>public.platform_limit('post') then raise exception 'post_too_long'; end if;
 return new;
end $$;
create trigger platform_post_length before insert on public.community_posts for each row execute function public.guard_post_length();
-- Covers sign-up and an anonymous session upgrading to a permanent account.
create function public.guard_registration() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if not coalesce(new.is_anonymous,false) and (tg_op='INSERT' or coalesce(old.is_anonymous,false)) then
  if public.maintenance_active() then raise exception 'maintenance'; end if;
  if not public.platform_feature('reg') then raise exception 'registration_closed'; end if;
 end if;
 return new;
end $$;
create trigger platform_registration before insert or update of is_anonymous on auth.users for each row execute function public.guard_registration();

-- Replace the two hard-coded intervals only; signature, owner, settings and ACL must stay identical.
do $patch$
declare item record; fn pg_proc; ddl text; meta jsonb;
begin
 for item in select * from (values
  ('public.open_event_room(uuid,uuid)','interval ''15 minutes''','make_interval(mins=>public.platform_limit(''early''))'),
  ('public.request_game_uid_change(text)','interval ''30 days''','make_interval(days=>public.platform_limit(''uid''))'),
  ('public.competition_integrity()','t.state<>''COMPLETED''','t.state not in (''COMPLETED'',''CANCELLED'')'),
  ('public.command_competition(uuid,jsonb)','t.state<>''COMPLETED''','t.state not in (''COMPLETED'',''CANCELLED'')')
 ) x(signature,anchor,replacement) loop
  select * into strict fn from pg_proc where oid=to_regprocedure(item.signature);
  meta:=to_jsonb(fn)-'prosrc';
  ddl:=pg_get_functiondef(fn.oid);
  if (length(ddl)-length(replace(ddl,item.anchor,'')))<>length(item.anchor) then raise exception 'Migration 25 anchor drift: %',item.signature; end if;
  execute replace(ddl,item.anchor,item.replacement);
  if not exists(select from pg_proc p where p.oid=fn.oid and to_jsonb(p)-'prosrc'=meta) then raise exception 'Migration 25 postcondition failed: %',item.signature; end if;
 end loop;
end $patch$;

create function public.maintenance_label(m public.app_maintenance) returns text
language sql immutable set search_path=pg_catalog as $$
 select 'Bảo trì từ '||to_char(m.starts_at at time zone 'Asia/Ho_Chi_Minh','HH24:MI DD/MM')||', dự kiến '||
  case when m.minutes<60 then m.minutes||' phút' else trim_scale(round(m.minutes/60.0,1))||' giờ' end
$$;
create function public.start_maintenance(p_delay_minutes integer,p_minutes integer,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason); m public.app_maintenance;
begin
 if p_delay_minutes is null or p_delay_minutes not in (0,15,30) or p_minutes is null or p_minutes not in (20,60,180) then raise exception 'invalid_input'; end if;
 insert into public.app_maintenance(starts_at,minutes,started_by) values(statement_timestamp()+make_interval(mins=>p_delay_minutes),p_minutes,me)
  on conflict(one) do nothing returning * into m;
 if m.one is null then raise exception 'state_changed'; end if;
 perform public.platform_log(me,'set','Bật bảo trì','maintenance',null,'Hoạt động bình thường',public.maintenance_label(m),why);
end $$;
create function public.stop_maintenance() returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); m public.app_maintenance;
begin
 delete from public.app_maintenance where one returning * into m;
 if m.one is null then raise exception 'state_changed'; end if;
 perform public.platform_log(me,'set','Tắt bảo trì','maintenance',null,public.maintenance_label(m),'Hoạt động bình thường');
end $$;

do $$ declare p regprocedure; begin
 for p in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace and proname in (
  'config_fail','config_keys','config_number','config_text','color_luminance','color_contrast','check_app_config','config_diff','commit_app_config',
  'apply_app_config','rollback_app_config','read_app_config_admin','read_app_config','upload_app_asset','read_app_asset','platform_feature','platform_limit',
  'guard_room_feature','guard_community_feature','guard_tournament_feature','guard_broadcast_feature','guard_post_length','guard_registration',
  'maintenance_label','start_maintenance','stop_maintenance') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',p);
 end loop;
end $$;
grant execute on function public.apply_app_config(text,integer,jsonb,text),public.rollback_app_config(text,integer,integer,text),
 public.read_app_config_admin(text),public.upload_app_asset(text,text),public.start_maintenance(integer,integer,text),public.stop_maintenance() to authenticated;
grant execute on function public.read_app_config(),public.read_app_asset(uuid) to anon,authenticated;
select public.install_platform_write_guards();
notify pgrst,'reload schema';
commit;
