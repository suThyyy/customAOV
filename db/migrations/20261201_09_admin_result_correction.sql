-- Local review only. Match-ID-only correction; no activation or lifecycle writes.
begin;
do $$ begin
 if current_user<>'postgres' then raise exception 'Reviewed postgres operator required'; end if;
 if not exists(select from pg_attribute a join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum
   where a.attrelid='public.series_games'::regclass and a.attname='loser' and a.attgenerated='s'
   and regexp_replace(pg_get_expr(d.adbin,d.adrelid),'[[:space:]]','','g')=
    'CASEwinnerWHEN''a''::textTHEN''b''::textWHEN''b''::textTHEN''a''::textELSENULL::textEND') then
  raise exception 'Unreviewed generated loser contract';
 end if;
 if to_regprocedure('public.admin_correct_game_result(text,uuid,text,text,text,text,text)') is not null then
  raise exception 'Obsolete winner-correction signature present; stop and review';
 end if;
end $$;
create table public.admin_game_corrections (
 case_id text primary key check(length(btrim(case_id)) between 3 and 200),
 game_id uuid not null references public.series_games(id),
 old_match_id text not null, new_match_id text not null,
 confirmed_winner text not null check(confirmed_winner in ('a','b')),
 reason text not null check(length(btrim(reason)) between 10 and 2000),
 database_operator name not null, execution_role name not null,
 corrected_at timestamptz not null default clock_timestamp(),
 transaction_id bigint not null, backend_pid integer not null,
 consumed boolean not null default false
);
alter table public.admin_game_corrections enable row level security;
revoke all on public.admin_game_corrections from public,anon,authenticated,service_role;

create or replace function public.guard_finalized_game_v2() returns trigger
language plpgsql set search_path=pg_catalog,public as $$
begin
 -- Confirmed Games remain immutable even while release gates are OFF.
 if old.ended_at is not null then
  if tg_op='UPDATE' and current_user='postgres'
   -- loser is a stored generated expression of winner, unavailable in BEFORE
   -- triggers; winner remains in the comparison, so derived loser cannot change.
   and (to_jsonb(new)-'match_id'-'loser')=(to_jsonb(old)-'match_id'-'loser')
   and new.match_id is distinct from old.match_id then
   -- Consume authorization inside the trigger: precisely one matching UPDATE.
   update public.admin_game_corrections set consumed=true
   where game_id=old.id and not consumed and transaction_id=txid_current()
    and backend_pid=pg_backend_pid() and execution_role=current_user
    and old_match_id=old.match_id and new_match_id=new.match_id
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

create function public.admin_correct_game_match_id(
 p_case_id text,p_game_id uuid,p_expected_match_id text,p_new_match_id text,p_reason text) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,public as $$
declare g public.series_games; s public.room_series; previous public.admin_game_corrections;
begin
 -- SQL database identity, never JWT or application platform role.
 if current_user<>'postgres' then raise exception 'Database administrator required' using errcode='42501'; end if;
 if p_case_id is null or length(btrim(p_case_id)) not between 3 and 200
  or p_game_id is null or p_expected_match_id is null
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
  -- Replay is evidence of the earlier operation, not a claim about current ID.
  return jsonb_build_object('case_id',p_case_id,'game_id',p_game_id,'replayed',true);
 end if;
 -- Only Game changes: no Room/Series lock or update, no operational pause.
 select * into strict g from public.series_games where id=p_game_id for update;
 select * into strict s from public.room_series where id=g.series_id;
 if g.ended_at is null or g.match_id is null or g.winner is null then raise exception 'Confirmed Game required'; end if;
 if s.rules_version=2 then
  if g.confirmed_at is null or g.confirmed_by is null then raise exception 'Verified v2 confirmation required'; end if;
 elsif s.rules_version=1 then
  -- Verified legacy contract: END + winner/ID and retained host revision.
  -- Latest revision is original evidence; repeated admin changes are chained.
  if not exists(select from public.game_result_revisions v where v.game_id=g.id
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
commit;
