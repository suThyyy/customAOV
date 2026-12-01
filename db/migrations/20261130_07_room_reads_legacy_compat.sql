begin;
create function public.room_modes_require_legacy(p_room_id uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 perform public.require_room_organizer(p_room_id);
 if exists(select from public.rooms where id=p_room_id and lifecycle_contract_version=2) then raise exception 'Use Room Modes v2 lifecycle'; end if;
end $$;
revoke all on function public.room_modes_require_legacy(uuid) from public,anon,authenticated,service_role;
-- Preserve the reviewed legacy implementations; add only an outer contract gate.
-- This structural guard is NOT a replacement for the release's exact live source
-- fingerprint review. Reject ambiguous entry blocks instead of rewriting them.
do $$ declare sig text; definition text; body text; guarded text; extra text;
 target oid; before_metadata jsonb; body_position integer; expected_hash text; begin
 foreach sig in array array['close_open_room(uuid)','host_add_player_to_room(uuid,text)','host_kick_room_member(uuid,uuid)',
 'host_requeue_room_member(uuid,uuid)','prepare_next_open_room_round(uuid)','save_open_room_lineup(uuid,bigint,jsonb)',
 'replace_open_room_player(uuid,bigint,uuid)','swap_open_room_players(uuid,bigint,uuid,uuid)',
 'start_open_room_round(uuid)','end_open_room_round(uuid)','start_series_game(uuid,bigint)',
 'report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)','assign_series_game(uuid,bigint,uuid,text,jsonb)',
 'set_room_play_style(uuid,bigint,text)','set_room_allocation_mode(uuid,bigint,text)'] loop
  target:=to_regprocedure('public.'||sig);
  select p.prosrc,to_jsonb(p)-'prosrc' into strict body,before_metadata
   from pg_proc p join pg_language l on l.oid=p.prolang
   where p.oid=target and l.lanname='plpgsql' and p.prosecdef
    and p.proowner='postgres'::regrole and p.proargnames[1]='p_room_id';
  if exists(select from pg_proc where pronamespace='public'::regnamespace
    and proname=split_part(sig,'(',1) and oid<>target)
   or position('room_modes_require_legacy' in body)>0
   or substring(body from '\mbegin\M[[:space:]]+perform public\.require_room_organizer\(p_room_id\);') is null
   or regexp_replace(body,'\mbegin\M','__ROOM_MODES_ENTRY__','i') not like
    '%__ROOM_MODES_ENTRY__' || E'\n perform public.require_room_organizer(p_room_id);%' then
   raise exception 'Unreviewed or ambiguous legacy entry block: %',sig;
  end if;
  extra:=E'\n perform public.room_modes_require_legacy(p_room_id);';
  if sig like 'report_series_result%' then extra:=extra||E'\n if p_correct and (select results_locked from public.room_modes_release) then raise exception ''RESULT_FINALIZED''; end if;'; end if;
  guarded:=regexp_replace(body,'\mbegin\M','begin'||extra,'i');
  if guarded=body then raise exception 'Cannot locate legacy entry block: %',sig; end if;
  -- Reviewed live project mbgiwrocfacxianindfp, 2026-12-01. Only CRLF/LF and
  -- outer whitespace normalize; no SQL tokens/comments/business body are removed.
  select digest into strict expected_hash from (values
   ('close_open_room(uuid)','1a5b0c794f3b5c2441e5e982997a9412'),
   ('host_add_player_to_room(uuid,text)','aca83dab7f49e6e89d76737316636991'),
   ('host_kick_room_member(uuid,uuid)','71841a80dc833e8d347ff40fa5d721a5'),
   ('host_requeue_room_member(uuid,uuid)','ccf18e4b52c5594ea20a350aa54eeadb'),
   ('prepare_next_open_room_round(uuid)','af77e27b1b94f0be5a15db0302eaaea1'),
   ('save_open_room_lineup(uuid,bigint,jsonb)','5dfdfc7c865db8dca48df8f85eaf3ad8'),
   ('replace_open_room_player(uuid,bigint,uuid)','e42d221a8d29b18a160fb4274a267325'),
   ('swap_open_room_players(uuid,bigint,uuid,uuid)','ef2be9c6f923e4cd71f7defc987c13d7'),
   ('start_open_room_round(uuid)','7c00a3039466d4c4e125f50121cbcb4d'),
   ('end_open_room_round(uuid)','b81e20803f824b71bba3f8f6e4be8861'),
   ('start_series_game(uuid,bigint)','4732607142bccff9d4b2c21f9d15b112'),
   ('report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)','5553377f3353248f1fb1de5933c5f925'),
   ('assign_series_game(uuid,bigint,uuid,text,jsonb)','4829da4ac1ed4f2ba4d37b6991bed55e'),
   ('set_room_play_style(uuid,bigint,text)','d6bee1bab1eec4b4c74facf5e6cf3cae'),
   ('set_room_allocation_mode(uuid,bigint,text)','97db3a32fbcfaff3f0e00cf0e73d2924')
  ) reviewed(signature,digest) where signature=sig;
  if md5(btrim(replace(body,E'\r\n',E'\n'),E' \t\r\n'))<>expected_hash then
   raise exception 'Production legacy source drift: %',sig;
  end if;
  definition:=pg_get_functiondef(target);
  body_position:=position(body in definition);
  if body_position=0 then raise exception 'Cannot locate exact body: %',sig; end if;
  execute overlay(definition placing guarded from body_position for length(body));
  if (select to_jsonb(p)-'prosrc' from pg_proc p where oid=target) is distinct from before_metadata then
   raise exception 'Legacy function metadata changed: %',sig;
  end if;
 end loop;
end $$;

create function public.room_modes_membership_changed() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if exists(select from public.rooms where id=new.room_id and lifecycle_contract_version=2) then
  if new.status<>'active' and exists(select from public.rooms where id=new.room_id and phase_v2='PREPARING') then
   delete from public.room_current_players where room_id=new.room_id and member_id=new.id;
  end if;
  update public.rooms set version=version+1 where id=new.room_id;
 end if;
 return null;
end $$;
create trigger room_modes_membership after insert or update of status on public.room_members
 for each row execute function public.room_modes_membership_changed();
revoke all on function public.room_modes_membership_changed() from public,anon,authenticated,service_role;

create function public.read_room_state_v2(p_room_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms; sid uuid;
begin
 if not public.can_read_game_roster(p_room_id) then raise exception 'Room access denied' using errcode='42501'; end if;
 select * into strict r from public.rooms where id=p_room_id;
 select id into sid from public.room_series where room_id=r.id order by round_no desc limit 1;
 return jsonb_build_object('room',to_jsonb(r),'version',r.version,
  'members',coalesce((select jsonb_agg(to_jsonb(m) order by joined_at,id) from public.room_members m where room_id=r.id),'[]'),
  'queue',coalesce((select jsonb_agg(to_jsonb(q) order by queue_seq) from public.room_queue_entries q where room_id=r.id and status in ('waiting','selected')),'[]'),
  'currentPlayers',coalesce((select jsonb_agg(to_jsonb(p) order by slot) from public.room_current_players p where room_id=r.id),'[]'),
  'preparation',(select to_jsonb(p) from public.room_game_preparations p where room_id=r.id and state='draft'),
  'series',(select to_jsonb(s) from public.room_series s where id=sid),
  'games',coalesce((select jsonb_agg(to_jsonb(g) order by game_no) from public.series_games g where series_id=sid),'[]'),
  'gamePlayers',coalesce((select jsonb_agg(to_jsonb(p) order by slot) from public.game_players p join public.series_games g on g.id=p.game_id where g.series_id=sid),'[]'));
end $$;
create function public.read_game_detail_v2(p_game_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare g public.series_games; s public.room_series;
begin
 select * into g from public.series_games where id=p_game_id;
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 select * into strict s from public.room_series where id=g.series_id;
 if not public.can_read_game_roster(s.room_id) then raise exception 'Game access denied' using errcode='42501'; end if;
 return jsonb_build_object('game',to_jsonb(g),'series',to_jsonb(s),'roster',public.read_game_roster(g.id),
  'provenance','HOST_REPORTED','verification','UNVERIFIED',
  'revisions',coalesce((select jsonb_agg(to_jsonb(v) order by id) from public.game_result_revisions v where game_id=g.id),'[]'));
end $$;
create function public.read_room_history_v2(p_room_id uuid,p_limit integer default 20,p_before_round integer default null,p_before_game integer default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 if not public.can_read_game_roster(p_room_id) then raise exception 'Room access denied' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(to_jsonb(x) order by round_no desc,game_no desc) from (
  select g.*,s.round_no,s.best_of from public.series_games g join public.room_series s on s.id=g.series_id
  where s.room_id=p_room_id and (p_before_round is null or (s.round_no,g.game_no)<(p_before_round,p_before_game))
  order by s.round_no desc,g.game_no desc limit greatest(1,least(coalesce(p_limit,20),50))) x),'[]');
end $$;
create function public.configure_room_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_style text,p_mode text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version,'style',p_style,'mode',p_mode);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'configure',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.phase_v2 not in ('OPEN','PREPARING') or p_style is null or p_style not in ('fun','tryhard')
  or p_mode is null or p_mode not in ('random','tier','rank') then raise exception 'Invalid preparation configuration'; end if;
 if r.allocation_mode is distinct from p_mode then
  update public.room_current_players set team=null,skill_mode=null,skill_value=null,skill_score=null where room_id=r.id;
 end if;
 update public.rooms set play_style=p_style,allocation_mode=p_mode where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'configure',payload);
end $$;

create function public.discover_rooms_v2() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then raise exception 'Permanent account required' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',id,'room_name',room_name,'room_mode',room_mode,
  'best_of',best_of,'play_style',play_style,'allocation_mode',allocation_mode,'invite_code',invite_code,'lifecycle_contract_version',lifecycle_contract_version)
  order by created_at desc) from public.rooms where visibility='public' and status='open'),'[]');
end $$;

create or replace function public.read_room_capabilities(p_room_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms; enabled boolean; creation boolean;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then raise exception 'Permanent account required' using errcode='42501'; end if;
 if p_room_id is not null then
  select * into r from public.rooms where id=p_room_id and public.huy9_can_access_room(id);
  if not found then raise exception 'Room access denied' using errcode='42501'; end if;
 end if;
 select operate_enabled,create_enabled into enabled,creation from public.room_modes_release;
 return jsonb_build_object('schema_version',2,'lifecycle_contract_version',coalesce(r.lifecycle_contract_version,case when creation then 2 else 1 end),
  'room_mode',r.room_mode,'game_roster_snapshots',true,'v2_mutations_enabled',enabled and coalesce(r.lifecycle_contract_version=2,creation),
  'create_best_of',case when creation then jsonb_build_array(1,3,5,7) else jsonb_build_array(3,5,7) end,
  'planned_best_of',jsonb_build_array(1,3,5,7),'normal_enabled',enabled and creation,'between_game_preparation',enabled,
  'immutable_results_enabled',(select results_locked from public.room_modes_release),'hero_lane_timing','post_start_until_result_confirmation','hero_lane_integration_ready',enabled);
end $$;
do $$ declare sig text; begin
 foreach sig in array array['read_room_state_v2(uuid)','read_game_detail_v2(uuid)','read_room_history_v2(uuid,integer,integer,integer)','discover_rooms_v2()', 'configure_room_v2(uuid,bigint,uuid,text,text)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
  execute 'grant execute on function public.'||sig||' to authenticated';
 end loop;
end $$;
commit;
