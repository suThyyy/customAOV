-- Room flow v2 (base-workspace docs/project/GAP.md, decisions A–M chosen 10/12/2026).
-- Local review only. Applying to Supabase needs a separate Owner approval, after 01–07 → 09 → 08.
-- Every new command goes through room_v2_receipt/lock/finish: Host-only, row lock, version check,
-- idempotent replay by command_id. Confirmed Games stay immutable (guard_finalized_game_v2).
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regclass('public.admin_game_corrections') is null then raise exception 'Apply 20261201_09 first'; end if;
end $$;

-- M: soft-cancel. A cancelled Game keeps its sealed roster but never counts toward the score.
-- Cancelled Games consume a game_no, so the 1..7 limit now applies to played Games only.
alter table public.series_games add column cancelled_at timestamptz;
alter table public.series_games drop constraint series_games_game_no_check;
alter table public.series_games add constraint series_games_game_no_check check(game_no between 1 and 99);
alter table public.room_game_preparations drop constraint room_game_preparations_planned_game_no_check;
alter table public.room_game_preparations add constraint room_game_preparations_planned_game_no_check check(planned_game_no between 1 and 99);
-- H: 'requeue' sends the players of the finished Game to the back of the queue.
alter table public.room_game_preparations drop constraint room_game_preparations_rotation_check;
alter table public.room_game_preparations add constraint room_game_preparations_rotation_check check(rotation in ('keep','refresh','requeue'));
-- Stopped Series are complete without a winner.
alter table public.room_series add column aborted boolean not null default false;
-- F: Match ID is optional; a revision records what the Host entered, possibly nothing.
alter table public.game_result_revisions alter column match_id drop not null;

-- In-game lobby code per Game. Not part of read_room_state_v2, which every member reads.
create table public.game_lobby_codes(
 game_id uuid primary key references public.series_games(id),
 room_id uuid not null references public.rooms(id),
 code text not null check(code ~ '^[[:alnum:]]{1,20}$'),
 updated_by uuid not null,
 updated_at timestamptz not null default statement_timestamp()
);
alter table public.game_lobby_codes enable row level security;
revoke all on public.game_lobby_codes from public,anon,authenticated,service_role;

-- E: visibility can change while the Room is open.
create function public.set_room_visibility_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_visibility text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version,'visibility',p_visibility);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'visibility',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if p_visibility is null or p_visibility not in ('public','private') then raise exception 'Invalid visibility'; end if;
 update public.rooms set visibility=p_visibility where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'visibility',payload);
end $$;

create function public.set_game_lobby_code_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid,p_code text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; g public.series_games; payload jsonb; result jsonb; v_code text:=nullif(btrim(p_code),'');
begin
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id,'code',v_code);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'lobby_code',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select games.* into g from public.series_games games join public.room_series s on s.id=games.series_id
  where games.id=p_game_id and s.room_id=r.id for update of games;
 if not found or g.ended_at is not null or r.phase_v2<>'IN_GAME' then raise exception 'INVALID_GAME_STATE'; end if;
 if v_code is null then
  delete from public.game_lobby_codes where game_id=g.id;
 else
  if v_code !~ '^[[:alnum:]]{1,20}$' then raise exception 'Invalid lobby code'; end if;
  insert into public.game_lobby_codes(game_id,room_id,code,updated_by) values(g.id,r.id,v_code,auth.uid())
  on conflict(game_id) do update set code=excluded.code,updated_by=excluded.updated_by,updated_at=statement_timestamp();
 end if;
 return public.room_v2_finish(r.id,p_command_id,'lobby_code',payload,jsonb_build_object('game_id',g.id));
end $$;

-- Readable only by the Host and the ten players of that Game; previous_code ("Dùng lại") only by the Host.
create function public.read_game_lobby_code_v2(p_game_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare g public.series_games; r public.rooms; is_host boolean;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 select * into g from public.series_games where id=p_game_id;
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 select rooms.* into strict r from public.rooms join public.room_series s on s.room_id=rooms.id where s.id=g.series_id;
 is_host:=r.host_user_id=auth.uid();
 if not is_host and not exists(select from public.game_players p join public.room_members m on m.id=p.member_id
   where p.game_id=g.id and m.user_id=auth.uid() and m.status='active') then
  raise exception 'Lobby code access denied' using errcode='42501';
 end if;
 -- Codes stay stored for "Dùng lại" but are only shown while the Game is running.
 return jsonb_build_object('game_id',g.id,'code',case when g.ended_at is null then (select code from public.game_lobby_codes where game_id=g.id) end,
  'previous_code',case when is_host then (select c.code from public.game_lobby_codes c
   where c.room_id=r.id and c.game_id<>g.id order by c.updated_at desc limit 1) end);
end $$;

-- M: cancel the running Game and return to preparation with the same ten players and teams.
create function public.cancel_game_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; g public.series_games; payload jsonb; result jsonb; prep uuid;
begin
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'cancel',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select games.* into g from public.series_games games join public.room_series s on s.id=games.series_id
  where games.id=p_game_id and s.room_id=r.id for update of games;
 if not found or g.ended_at is not null or r.phase_v2<>'IN_GAME' then raise exception 'INVALID_GAME_STATE'; end if;
 update public.series_games set ended_at=statement_timestamp(),cancelled_at=statement_timestamp() where id=g.id;
 prep:=public.room_v2_prepare(r.id,true,g.series_id);
 return public.room_v2_finish(r.id,p_command_id,'cancel',payload,jsonb_build_object('game_id',g.id,'preparation_id',prep));
end $$;

-- Stop a COMPETITIVE Series between Games. A running Game must be cancelled first.
create function public.abort_series_v2(p_room_id uuid,p_version bigint,p_command_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; s public.room_series; payload jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'abort',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select * into s from public.room_series where room_id=r.id and not complete for update;
 if not found or r.room_mode<>'COMPETITIVE' or r.phase_v2 not in ('BETWEEN_GAMES','PREPARING') then raise exception 'INVALID_PHASE'; end if;
 if exists(select from public.series_games where series_id=s.id and ended_at is null) then raise exception 'Cancel the running Game first'; end if;
 update public.room_series set complete=true,aborted=true where id=s.id;
 update public.room_game_preparations set state='discarded' where room_id=r.id and state='draft';
 delete from public.room_current_players where room_id=r.id;
 -- Selected players go back to waiting in their old order; the next preparation picks them again.
 update public.room_queue_entries set status='waiting',selected_round_no=null where room_id=r.id and status='selected';
 update public.rooms set phase_v2='SERIES_COMPLETE',current_round_state='ended' where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'abort',payload,jsonb_build_object('series_id',s.id));
end $$;

-- B/C: change Từng ván ↔ BO for the next Series; never while a Series is running.
create function public.set_room_format_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_room_mode text,p_best_of integer) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; next_phase text;
begin
 payload:=jsonb_build_object('version',p_version,'room_mode',p_room_mode,'best_of',p_best_of);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'format',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if p_room_mode is null or p_room_mode not in ('NORMAL','COMPETITIVE')
  or (p_room_mode='NORMAL' and p_best_of is not null)
  or (p_room_mode='COMPETITIVE' and (p_best_of is null or p_best_of not in (1,3,5,7))) then raise exception 'Invalid Room configuration'; end if;
 if exists(select from public.room_series where room_id=r.id and not complete)
  or r.phase_v2 not in ('OPEN','PREPARING','MATCH_COMPLETE','SERIES_COMPLETE') then raise exception 'INVALID_PHASE'; end if;
 next_phase:=case
  when r.phase_v2='MATCH_COMPLETE' and p_room_mode='COMPETITIVE' then 'SERIES_COMPLETE'
  when r.phase_v2='SERIES_COMPLETE' and p_room_mode='NORMAL' then 'MATCH_COMPLETE'
  else r.phase_v2 end;
 -- Rotation needs a finished Game; a Room whose only Series was stopped before any Game restarts as OPEN.
 if next_phase='MATCH_COMPLETE' and not exists(select from public.series_games g join public.room_series s on s.id=g.series_id
   where s.room_id=r.id and g.cancelled_at is null) then next_phase:='OPEN'; end if;
 update public.rooms set room_mode=p_room_mode,best_of=p_best_of,phase_v2=next_phase where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'format',payload);
end $$;

-- D: raise BO only while the Series is still running; score is kept.
create function public.upgrade_series_best_of_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_best_of integer) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; s public.room_series; payload jsonb; result jsonb;
begin
 payload:=jsonb_build_object('version',p_version,'best_of',p_best_of);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'upgrade',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select * into s from public.room_series where room_id=r.id and not complete for update;
 if not found or r.room_mode<>'COMPETITIVE' or p_best_of is null or p_best_of not in (3,5,7) or p_best_of<=s.best_of then
  raise exception 'INVALID_UPGRADE';
 end if;
 update public.room_series set best_of=p_best_of where id=s.id;
 update public.rooms set best_of=p_best_of where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'upgrade',payload,jsonb_build_object('series_id',s.id));
end $$;

-- I: after a finished Series, start the next one with or without the same ten players and teams.
create function public.prepare_next_series_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_keep_players boolean) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; prep uuid;
begin
 payload:=jsonb_build_object('version',p_version,'keep_players',p_keep_players);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'next_series',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.phase_v2<>'SERIES_COMPLETE' or p_keep_players is null
  or exists(select from public.room_series where room_id=r.id and not complete) then raise exception 'INVALID_PHASE'; end if;
 prep:=public.room_v2_prepare(r.id,p_keep_players,null);
 return public.room_v2_finish(r.id,p_command_id,'next_series',payload,jsonb_build_object('preparation_id',prep));
end $$;

-- J/H: move a member to the back of the queue before the Game starts; a waiting player fills the slot.
create function public.requeue_room_member_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_member_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; entry public.room_queue_entries; waiting public.room_queue_entries;
 cur public.room_current_players;
begin
 payload:=jsonb_build_object('version',p_version,'member_id',p_member_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'requeue',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.phase_v2 not in ('OPEN','PREPARING') then raise exception 'INVALID_PHASE'; end if;
 perform 1 from public.room_members where id=p_member_id and room_id=r.id and status='active' for update;
 if not found then raise exception 'Active membership required'; end if;
 select * into entry from public.room_queue_entries where room_id=r.id and member_id=p_member_id and status in ('waiting','selected') for update;
 if not found then raise exception 'Queue entry required'; end if;
 select * into cur from public.room_current_players where room_id=r.id and member_id=p_member_id;
 update public.room_queue_entries set status='removed' where id=entry.id;
 delete from public.room_current_players where room_id=r.id and member_id=p_member_id;
 insert into public.room_queue_entries(room_id,member_id) values(r.id,p_member_id);
 if cur.member_id is not null then
  select e.* into waiting from public.room_queue_entries e join public.room_members m on m.id=e.member_id
   where e.room_id=r.id and e.status='waiting' and m.status='active' and e.member_id<>p_member_id
   order by e.queue_seq limit 1 for update of e;
  if waiting.id is not null then
   update public.room_queue_entries set status='selected',selected_round_no=r.current_round_no where id=waiting.id;
   insert into public.room_current_players(room_id,round_no,member_id,queue_entry_id,slot,preparation_id)
   values(r.id,r.current_round_no,waiting.member_id,waiting.id,cur.slot,cur.preparation_id);
  end if;
 end if;
 return public.room_v2_finish(r.id,p_command_id,'requeue',payload);
end $$;

-- K: what an invited account sees before joining. No member list and no user ids.
create function public.read_room_invite_preview_v2(p_invite_code text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms;
begin
 if auth.uid() is null or coalesce(auth.role(),'')<>'authenticated' or public.huy9_is_anonymous_session() then
  raise exception 'Permanent account required' using errcode='42501';
 end if;
 select * into r from public.rooms where invite_code=btrim(p_invite_code) and lifecycle_contract_version=2;
 if not found then raise exception 'Room not found' using errcode='P0002'; end if;
 return jsonb_build_object('room_id',r.id,'room_name',r.room_name,'room_mode',r.room_mode,'best_of',r.best_of,
  'play_style',r.play_style,'visibility',r.visibility,'status',r.status,'phase',r.phase_v2,
  'host_name',coalesce((select display_name from public.room_members where room_id=r.id and user_id=r.host_user_id),
   (select display_name from public.profiles where id=r.host_user_id)),
  'active_members',(select count(*) from public.room_members where room_id=r.id and status='active'),
  'my_status',(select status from public.room_members where room_id=r.id and user_id=auth.uid()));
end $$;

-- H: same as 20261130_06 plus the 'requeue' action.
create or replace function public.rotate_normal_match_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_completed_game_id uuid,p_action text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; payload jsonb; result jsonb; latest uuid; prep uuid;
begin
 payload:=jsonb_build_object('version',p_version,'completed_game_id',p_completed_game_id,'action',p_action);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'rotate',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if r.room_mode<>'NORMAL' or r.phase_v2<>'MATCH_COMPLETE' or p_action is null or p_action not in ('keep','refresh','requeue') then raise exception 'INVALID_PHASE_OR_ROTATION'; end if;
 select g.id into latest from public.series_games g join public.room_series s on s.id=g.series_id
  where s.room_id=r.id order by s.round_no desc,g.game_no desc limit 1;
 if latest is distinct from p_completed_game_id then raise exception 'Completed Game changed'; end if;
 if p_action='refresh' then
  -- Playing membership includes the Host if they played. Ownership/roles are separate.
  update public.room_members set status='left',left_at=statement_timestamp()
   where room_id=r.id and status='active' and id in(select member_id from public.game_players where game_id=latest);
  update public.room_queue_entries set status='removed' where room_id=r.id and status in ('waiting','selected')
   and member_id in(select member_id from public.game_players where game_id=latest);
 elsif p_action='requeue' then
  update public.room_queue_entries set status='removed' where room_id=r.id and status in ('waiting','selected')
   and member_id in(select member_id from public.game_players where game_id=latest);
  insert into public.room_queue_entries(room_id,member_id)
  select r.id,p.member_id from public.game_players p join public.room_members m on m.id=p.member_id
  where p.game_id=latest and m.room_id=r.id and m.status='active' order by p.slot;
 end if;
 prep:=public.room_v2_prepare(r.id,p_action='keep');
 update public.room_game_preparations set rotation=p_action where id=prep;
 return public.room_v2_finish(r.id,p_command_id,'rotate',payload,jsonb_build_object('preparation_id',prep));
end $$;

-- F: same as 20261130_05 but the Match ID may be empty (stored as NULL).
create or replace function public.confirm_game_result_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid,p_match_id text,p_winner text,p_confirm boolean) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; g public.series_games; s public.room_series; payload jsonb; result jsonb; blue integer; red integer; finished boolean;
 v_match text:=nullif(btrim(p_match_id),'');
begin
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id,'match_id',v_match,'winner',p_winner,'confirm',p_confirm);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'confirm',payload); if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select games.* into g from public.series_games games join public.room_series series on series.id=games.series_id where games.id=p_game_id and series.room_id=r.id for update of games;
 if not found then raise exception 'Game access denied' using errcode='42501'; end if;
 if g.ended_at is not null then raise exception 'RESULT_FINALIZED'; end if;
 if r.phase_v2<>'IN_GAME' or p_confirm is not true or length(v_match)>128 or coalesce(p_winner,'') not in ('a','b') then raise exception 'Confirmed winner required'; end if;
 if jsonb_array_length(g.assignments) not in (0,10) or exists(select from jsonb_array_elements(g.assignments) a where a->>'hero' is null or a->>'lane' is null) then raise exception 'Complete assignments first'; end if;
 select * into strict s from public.room_series where id=g.series_id and not complete for update;
 update public.series_games set match_id=v_match,winner=p_winner,ended_at=statement_timestamp(),confirmed_at=statement_timestamp(),confirmed_by=auth.uid() where id=g.id;
 insert into public.game_result_revisions(game_id,match_id,winner,reporter) values(g.id,v_match,p_winner,auth.uid());
 select count(*) filter(where winner='a'),count(*) filter(where winner='b') into blue,red from public.series_games where series_id=s.id and ended_at is not null;
 finished:=greatest(blue,red)>=s.best_of/2+1;
 update public.room_series set blue_wins=blue,red_wins=red,complete=finished where id=s.id;
 update public.rooms set phase_v2=case when not finished then 'BETWEEN_GAMES' when room_mode='NORMAL' then 'MATCH_COMPLETE' else 'SERIES_COMPLETE' end,
  current_round_state=case when finished then 'ended' else 'active' end where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'confirm',payload,jsonb_build_object('game_id',g.id,'series_id',s.id));
end $$;

-- L: same as 20261130_05; the Host also joins the queue as the first player.
create or replace function public.create_room_v2(p_command_id uuid,p_name text,p_room_mode text default 'NORMAL',p_best_of integer default null,
 p_visibility text default 'private',p_style text default 'fun',p_mode text default 'random') returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,extensions as $$
declare payload jsonb; result jsonb; host_member uuid;
begin
 perform public.require_room_organizer(null);
 if not coalesce((select create_enabled from public.room_modes_release),false) then raise exception 'ROOM_MODES_V2_NOT_READY'; end if;
 payload:=jsonb_build_object('name',btrim(p_name),'room_mode',p_room_mode,'best_of',p_best_of,'visibility',p_visibility,'style',p_style,'mode',p_mode);
 if exists(select from public.rooms where id=p_command_id) then
  result:=public.room_v2_receipt(p_command_id,p_command_id,'create',payload);
  if result is null then raise exception 'COMMAND_PAYLOAD_MISMATCH'; end if;
  return result;
 end if;
 if p_command_id is null or coalesce(length(btrim(p_name)),0) not between 3 and 60
  or p_room_mode is null or p_room_mode not in ('NORMAL','COMPETITIVE')
  or p_visibility is null or p_visibility not in ('public','private') or p_style is null or p_style not in ('fun','tryhard')
  or p_mode is null or p_mode not in ('random','tier','rank')
  or (p_room_mode='NORMAL' and p_best_of is not null)
  or (p_room_mode='COMPETITIVE' and (p_best_of is null or p_best_of not in (1,3,5,7))) then raise exception 'Invalid Room configuration'; end if;
 -- Advisory lock serializes duplicate create commands before the Room row exists.
 perform pg_advisory_xact_lock(hashtextextended(p_command_id::text,0));
 if exists(select from public.rooms where id=p_command_id) then
  result:=public.room_v2_receipt(p_command_id,p_command_id,'create',payload);
  if result is null then raise exception 'COMMAND_PAYLOAD_MISMATCH'; end if;
  return result;
 end if;
 insert into public.rooms(id,host_user_id,invite_code,room_name,best_of,visibility,play_style,allocation_mode,room_mode,lifecycle_contract_version,phase_v2)
 values(p_command_id,auth.uid(),encode(extensions.gen_random_bytes(18),'hex'),btrim(p_name),p_best_of,p_visibility,p_style,p_mode,p_room_mode,2,'OPEN');
 insert into public.room_members(room_id,user_id,member_kind,display_name)
 values(p_command_id,auth.uid(),'account',left(coalesce(nullif(btrim((select display_name from public.profiles where id=auth.uid())),''),'Chủ phòng'),40))
 returning id into host_member;
 insert into public.room_queue_entries(room_id,member_id) values(p_command_id,host_member);
 return public.room_v2_finish(p_command_id,p_command_id,'create',payload);
end $$;

-- M: same as 20261130_07 but cancelled Games are hidden from history. read_room_state_v2 still
-- returns them with cancelled_at so the Room can show the current Series correctly.
create or replace function public.read_room_history_v2(p_room_id uuid,p_limit integer default 20,p_before_round integer default null,p_before_game integer default null) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 if not public.can_read_game_roster(p_room_id) then raise exception 'Room access denied' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(to_jsonb(x) order by round_no desc,game_no desc) from (
  select g.*,s.round_no,s.best_of from public.series_games g join public.room_series s on s.id=g.series_id
  where s.room_id=p_room_id and g.cancelled_at is null and (p_before_round is null or (s.round_no,g.game_no)<(p_before_round,p_before_game))
  order by s.round_no desc,g.game_no desc limit greatest(1,least(coalesce(p_limit,20),50))) x),'[]');
end $$;

-- F: an administrator can add a Match ID to a Game confirmed without one (expected NULL).
alter table public.admin_game_corrections alter column old_match_id drop not null;

create or replace function public.guard_finalized_game_v2() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 -- Same as 20261201_09 except old_match_id may be NULL.
 if old.ended_at is not null then
  if tg_op='UPDATE' and current_user='postgres'
   and (to_jsonb(new)-'match_id'-'loser')=(to_jsonb(old)-'match_id'-'loser')
   and new.match_id is distinct from old.match_id then
   update public.admin_game_corrections set consumed=true
   where game_id=old.id and not consumed and transaction_id=txid_current()
    and backend_pid=pg_backend_pid() and execution_role=current_user
    and old_match_id is not distinct from old.match_id and new_match_id=new.match_id
    and confirmed_winner=old.winner;
   if found then return new; end if;
  end if;
  if tg_op='DELETE' or new is distinct from old then
   raise exception 'RESULT_FINALIZED_OR_GAME_IDENTITY_IMMUTABLE';
  end if;
 end if;
 if coalesce((select results_locked from public.room_modes_release),false) then
  if tg_op='DELETE' or new.id<>old.id or new.series_id<>old.series_id
   or new.game_no<>old.game_no or new.started_at<>old.started_at then
   raise exception 'RESULT_FINALIZED_OR_GAME_IDENTITY_IMMUTABLE';
  end if;
 end if;
 return new;
end $$;

-- Same as 20261201_09 except p_expected_match_id NULL means "the Game has no Match ID yet".
create or replace function public.admin_correct_game_match_id(
 p_case_id text,p_game_id uuid,p_expected_match_id text,p_new_match_id text,p_reason text) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,public as $$
declare g public.series_games; s public.room_series; previous public.admin_game_corrections;
begin
 if current_user<>'postgres' then raise exception 'Database administrator required' using errcode='42501'; end if;
 if p_case_id is null or length(btrim(p_case_id)) not between 3 and 200
  or p_game_id is null
  or p_reason is null or length(btrim(p_reason)) not between 10 and 2000
  or p_new_match_id is null or length(btrim(p_new_match_id)) not between 1 and 128 then
  raise exception 'Invalid correction input';
 end if;
 perform pg_advisory_xact_lock(hashtextextended('admin-match-id:'||p_case_id,0));
 select * into previous from public.admin_game_corrections where case_id=p_case_id;
 if found then
  if previous.game_id is distinct from p_game_id or previous.old_match_id is distinct from p_expected_match_id
   or previous.new_match_id is distinct from btrim(p_new_match_id)
   or previous.reason is distinct from btrim(p_reason) or not previous.consumed then
   raise exception 'CASE_ID_CONFLICT';
  end if;
  return jsonb_build_object('case_id',p_case_id,'game_id',p_game_id,'replayed',true);
 end if;
 select * into strict g from public.series_games where id=p_game_id for update;
 select * into strict s from public.room_series where id=g.series_id;
 if g.ended_at is null or g.cancelled_at is not null or g.winner is null then raise exception 'Confirmed Game required'; end if;
 if s.rules_version=2 then
  if g.confirmed_at is null or g.confirmed_by is null then raise exception 'Verified v2 confirmation required'; end if;
 elsif s.rules_version=1 then
  if g.match_id is null or not exists(select from public.game_result_revisions v where v.game_id=g.id
    and v.id=(select max(id) from public.game_result_revisions where game_id=g.id)
    and v.winner=g.winner and (v.match_id=g.match_id or exists(
     select from public.admin_game_corrections c where c.game_id=g.id and c.consumed
      and c.new_match_id=g.match_id and c.confirmed_winner=g.winner))) then
   raise exception 'Unsupported legacy confirmation evidence';
  end if;
 else raise exception 'Unsupported confirmation contract'; end if;
 if g.match_id is distinct from p_expected_match_id then raise exception 'STALE_EXPECTED_MATCH_ID'; end if;
 if g.match_id=btrim(p_new_match_id) then raise exception 'No Match ID change requested'; end if;
 insert into public.admin_game_corrections(case_id,game_id,old_match_id,new_match_id,confirmed_winner,reason,database_operator,execution_role,transaction_id,backend_pid)
 values(p_case_id,g.id,g.match_id,btrim(p_new_match_id),g.winner,btrim(p_reason),session_user,current_user,txid_current(),pg_backend_pid());
 update public.series_games set match_id=btrim(p_new_match_id) where id=g.id;
 if not exists(select from public.admin_game_corrections where case_id=p_case_id and consumed) then
  raise exception 'Correction authorization was not consumed';
 end if;
 return jsonb_build_object('case_id',p_case_id,'game_id',g.id,'match_id',btrim(p_new_match_id),'replayed',false);
end $$;
revoke all on function public.admin_correct_game_match_id(text,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_correct_game_match_id(text,uuid,text,text,text) to postgres;
revoke all on function public.guard_finalized_game_v2() from public,anon,authenticated,service_role;

do $$ declare sig text; begin
 foreach sig in array array['set_room_visibility_v2(uuid,bigint,uuid,text)','set_game_lobby_code_v2(uuid,bigint,uuid,uuid,text)',
 'read_game_lobby_code_v2(uuid)','cancel_game_v2(uuid,bigint,uuid,uuid)','abort_series_v2(uuid,bigint,uuid)',
 'set_room_format_v2(uuid,bigint,uuid,text,integer)','upgrade_series_best_of_v2(uuid,bigint,uuid,integer)',
 'prepare_next_series_v2(uuid,bigint,uuid,boolean)','requeue_room_member_v2(uuid,bigint,uuid,uuid)',
 'read_room_invite_preview_v2(text)','rotate_normal_match_v2(uuid,bigint,uuid,uuid,text)',
 'confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)','create_room_v2(uuid,text,text,integer,text,text,text)'] loop
  execute 'revoke all on function public.'||sig||' from public,anon,authenticated,service_role';
  execute 'grant execute on function public.'||sig||' to authenticated';
 end loop;
end $$;
notify pgrst, 'reload schema';
commit;
