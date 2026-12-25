-- HUY-114: the tournament BTC chooses which team plays the blue side (first pick) in each Game.
-- Side letters a/b keep identifying the two TEAMS everywhere (scores, winners, rosters). This only records
-- which of them sits on the blue side, so no applied object, score or snapshot changes.
-- Applies after 20261222_26_platform_admin_moderation.sql as postgres; does not depend on 20261225_29.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if to_regprocedure('public.install_platform_write_guards()') is null
  or to_regprocedure('public.command_competition_room(uuid,bigint,uuid,jsonb)') is null
  or to_regprocedure('public.read_competition_room(uuid)') is null
  or not exists(select from pg_constraint where conrelid=to_regclass('public.competition_tournaments') and conname='competition_cancel_pair') then
  raise exception 'Apply 20261222_26 first';
 end if;
 if to_regclass('public.competition_game_sides') is not null then raise exception 'Migration 30 is already applied'; end if;
end $$;

create table public.competition_game_sides (
 room_id uuid not null references public.rooms on delete cascade,
 game_no integer not null check(game_no>=1),
 blue_side text not null check(blue_side in ('a','b')),
 set_by uuid not null references auth.users,
 set_at timestamptz not null default statement_timestamp(),
 primary key(room_id,game_no)
);
alter table public.competition_game_sides enable row level security;
revoke all on public.competition_game_sides from public,anon,authenticated,service_role;
select public.install_platform_write_guards();

-- Same lock order, version check and receipts as command_competition_room. The server picks the Game:
-- the one being played, otherwise the next one. Finished Games can never be changed.
create function public.set_competition_game_side(p_room_id uuid,p_version bigint,p_command_id uuid,p_blue_side text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare t public.competition_tournaments;m public.competition_matches;r public.rooms;
 me uuid:=public.community_require_uid(); old public.competition_receipts; n integer; result jsonb;
 payload jsonb:=jsonb_build_object('room_id',p_room_id,'version',p_version,'action',jsonb_build_object('type','side','blue_side',p_blue_side));
begin
 perform public.competition_lock();
 select * into r from public.rooms where id=p_room_id;
 if not found or r.competition_tournament_id is null then raise exception 'NOT_TOURNAMENT_ROOM';end if;
 t:=public.competition_btc(r.competition_tournament_id);
 select cm.* into strict m from public.competition_matches cm where cm.tournament_id=t.id and cm.node_id=r.competition_node_id for update;
 select rr.* into strict r from public.rooms rr where rr.id=p_room_id for update;
 if p_command_id is null or p_blue_side is null or p_blue_side not in ('a','b') then raise exception 'INVALID_INPUT';end if;
 select * into old from public.competition_receipts where actor_id=me and command_id=p_command_id;
 if found then
  if old.payload is distinct from payload then raise exception 'COMMAND_MISMATCH';end if;
  return old.result||jsonb_build_object('replayed',true);
 end if;
 if r.status<>'open' then raise exception 'ROOM_CLOSED';end if;
 if r.version is distinct from p_version then raise exception 'STALE_VERSION' using errcode='40001';end if;
 if m.finalized_at is not null or t.state in ('COMPLETED','CANCELLED') then raise exception 'SERIES_FINALIZED';end if;
 if m.team_a is null or m.team_b is null or r.competition_team_a_id is distinct from m.team_a
  or r.competition_team_b_id is distinct from m.team_b then raise exception 'STALE_MATCHUP';end if;
 select coalesce(max(g.game_no) filter(where g.ended_at is null),max(g.game_no)+1,1) into n
  from public.series_games g where g.series_id=m.series_id;
 insert into public.competition_game_sides(room_id,game_no,blue_side,set_by) values(r.id,n,p_blue_side,me)
  on conflict(room_id,game_no) do update set blue_side=excluded.blue_side,set_by=excluded.set_by,set_at=statement_timestamp();
 update public.rooms set version=version+1 where id=r.id returning version into r.version;
 result:=jsonb_build_object('room_id',r.id,'version',r.version,'game_no',n,'blue_side',p_blue_side);
 insert into public.competition_receipts values(me,p_command_id,payload,result,statement_timestamp());
 return result||jsonb_build_object('replayed',false);
end $$;

-- Only explicit choices are returned. A Game without a row keeps the side of the closest earlier row, else team a is blue.
create function public.read_competition_game_sides(p_room_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare r public.rooms;m public.competition_matches; me uuid:=public.community_require_uid();
begin
 select * into r from public.rooms where id=p_room_id;
 if not found or r.competition_tournament_id is null then raise exception 'NOT_FOUND';end if;
 select * into strict m from public.competition_matches where tournament_id=r.competition_tournament_id and node_id=r.competition_node_id;
 if not exists(select from public.competition_tournaments where id=r.competition_tournament_id and btc_id=me)
  and not exists(select from public.competition_team_members where account_id=me and team_id in (m.team_a,m.team_b))
  and not public.huy9_can_access_room(r.id) then raise exception 'NOT_ALLOWED';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('game_no',s.game_no,'blue_side',s.blue_side) order by s.game_no)
  from public.competition_game_sides s where s.room_id=r.id),'[]');
end $$;

revoke all on function public.set_competition_game_side(uuid,bigint,uuid,text),public.read_competition_game_sides(uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.set_competition_game_side(uuid,bigint,uuid,text),public.read_competition_game_sides(uuid) to authenticated;
notify pgrst, 'reload schema';
commit;
