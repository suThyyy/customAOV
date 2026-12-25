-- After 23. Ordinary rooms only. Preserve the actual game counters for
-- room_modes_v2_postflight. The loser and best_of determine the official score.
begin;
alter table public.room_series add column forfeit_loser text
 check (forfeit_loser is null or (forfeit_loser in ('a','b') and complete and not aborted
 and best_of in (3,5,7) and blue_wins+red_wins>0));

create table public.room_series_forfeits (
 series_id uuid primary key references public.room_series(id),
 actor_id uuid not null,
 reason text not null check (length(btrim(reason))>0),
 recorded_at timestamptz not null default statement_timestamp()
);
alter table public.room_series_forfeits enable row level security;
revoke all on public.room_series_forfeits from public,anon,authenticated,service_role;

create or replace function public.cancel_game_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_game_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; s public.room_series; payload jsonb; result jsonb; prep uuid;
begin
 perform public.competition_forbid_ordinary(p_room_id);
 payload:=jsonb_build_object('version',p_version,'game_id',p_game_id);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'cancel',payload);
 if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 select series.* into s from public.room_series series join public.series_games g on g.series_id=series.id
 where series.room_id=r.id and not series.complete and g.id=p_game_id and g.ended_at is null
 for update of series,g;
 if not found or r.phase_v2<>'IN_GAME' then raise exception 'INVALID_GAME_STATE'; end if;
 update public.series_games set ended_at=statement_timestamp(),cancelled_at=statement_timestamp() where id=p_game_id;
 if r.room_mode='NORMAL' or (s.blue_wins=0 and s.red_wins=0) then
  -- Preserve the cancelled game and its sealed roster. A fresh round allows
  -- changing format and a new game #1 without reusing the old series key.
  update public.room_series set complete=true,aborted=true where id=s.id;
  prep:=public.room_v2_prepare(r.id,true,null);
 else
  prep:=public.room_v2_prepare(r.id,true,s.id);
 end if;
 return public.room_v2_finish(r.id,p_command_id,'cancel',payload,jsonb_build_object('game_id',p_game_id,'preparation_id',prep));
end $$;

create function public.forfeit_series_v2(p_room_id uuid,p_version bigint,p_command_id uuid,p_loser text,p_reason text,p_confirm boolean)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare r public.rooms; s public.room_series; payload jsonb; result jsonb;
begin
 perform public.competition_forbid_ordinary(p_room_id);
 payload:=jsonb_build_object('version',p_version,'loser',p_loser,'reason',btrim(p_reason),'confirm',p_confirm);
 result:=public.room_v2_receipt(p_room_id,p_command_id,'forfeit',payload);
 if result is not null then return result; end if;
 r:=public.room_v2_lock(p_room_id,p_version);
 if p_confirm is not true or coalesce(p_loser,'') not in ('a','b') or coalesce(p_reason,'') !~ '[^[:space:]]'
 then raise exception 'FORFEIT_CONFIRMATION_REQUIRED'; end if;
 select series.* into s from public.room_series series
 join public.room_game_preparations prep on prep.series_id=series.id and prep.room_id=series.room_id and prep.state='draft'
 where series.room_id=r.id and series.round_no=r.current_round_no and not series.complete
 and series.best_of in (3,5,7) and series.blue_wins+series.red_wins>0 for update of series,prep;
 if not found or r.room_mode<>'COMPETITIVE' or r.phase_v2<>'PREPARING'
 or exists(select from public.series_games where series_id=s.id and ended_at is null)
 then raise exception 'INVALID_PHASE'; end if;
 insert into public.room_series_forfeits(series_id,actor_id,reason) values(s.id,auth.uid(),btrim(p_reason));
 update public.room_series set complete=true,forfeit_loser=p_loser where id=s.id;
 update public.room_game_preparations set state='discarded' where room_id=r.id and state='draft';
 delete from public.room_current_players where room_id=r.id;
 update public.room_queue_entries set status='waiting',selected_round_no=null where room_id=r.id and status='selected';
 update public.rooms set phase_v2='SERIES_COMPLETE',current_round_state='ended' where id=r.id;
 return public.room_v2_finish(r.id,p_command_id,'forfeit',payload,jsonb_build_object('series_id',s.id));
end $$;
revoke all on function public.forfeit_series_v2(uuid,bigint,uuid,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.forfeit_series_v2(uuid,bigint,uuid,text,text,boolean) to authenticated;

-- The winner of the last played game may be the side forfeiting the series.
do $patch$
declare src text; patched text;
begin
 src:=pg_get_functiondef('public.control_broadcast(uuid,text,text,bigint,jsonb)'::regprocedure);
 patched:=replace(src,'preview:=jsonb_build_object(',
  $body$if s.forfeit_loser='a' then
   s.red_wins:=s.best_of/2+1;
   g.winner:='b';
  elsif s.forfeit_loser='b' then
   s.blue_wins:=s.best_of/2+1;
   g.winner:='a';
  end if;
  preview:=jsonb_build_object($body$);
 if patched=src then raise exception 'Unexpected control_broadcast definition'; end if;
 execute patched;
end $patch$;
notify pgrst,'reload schema';
commit;
