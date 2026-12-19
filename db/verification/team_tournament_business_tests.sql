-- REVIEW DATABASE ONLY. Creates synthetic auth fixtures inside a rollback transaction.
-- Confirm disposable DEV in the SAME SQL Editor request, as described below.
BEGIN;
-- SQL Editor: verify the selected project is disposable DEV. In the editor
-- buffer ONLY, manually add SET LOCAL competition.test_database = 'isolated';
-- immediately after BEGIN, then run the whole buffer in one request. Separate
-- SQL Editor runs may use different sessions. Never save that SET in this file.
do $$ begin
 if current_setting('competition.test_database',true) is distinct from 'isolated' then
  raise exception 'Run only in explicitly identified isolated database';
 end if;
end $$;
create function pg_temp.competition_actor(p_id uuid) returns void language plpgsql as $$
begin
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_id,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',p_id::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
end $$;
do $$
declare host uuid:=gen_random_uuid();u uuid;captain uuid;members uuid[]:='{}'; cid uuid:=gen_random_uuid();
 request_id uuid:=gen_random_uuid();team uuid;tour uuid:=gen_random_uuid();response jsonb;v bigint;i integer;
begin
 insert into auth.users(id,email) values(host,host::text||'@example.invalid');
 perform public.assign_platform_role(host,'admin','isolated fixture','Team Tournament verification');
 perform pg_temp.competition_actor(host);
 perform public.create_community(cid,jsonb_build_object('name','Competition verification','description','','rules','','join_mode','open','moderated',false));
 for i in 1..11 loop
  u:=gen_random_uuid();members:=array_append(members,u);
  insert into auth.users(id,email) values(u,u::text||'@example.invalid');
  perform pg_temp.competition_actor(u);
  select version into v from public.communities where id=cid;
  perform public.command_community(cid,v::integer,gen_random_uuid(),'{"type":"join"}');
 end loop;
 captain:=members[1];perform pg_temp.competition_actor(captain);
 response:=public.command_competition(request_id,jsonb_build_object('type','request_team','community_id',cid,'name','Team verification'));
 if exists(select from public.competition_teams where community_id=cid) then raise exception 'T01 failed';end if;
 perform pg_temp.competition_actor(host);
 response:=public.command_competition(gen_random_uuid(),jsonb_build_object('type','review_team','request_id',request_id,'decision','approve'));
 team:=(response->>'team_id')::uuid;
 if (select count(*) from public.competition_team_members where team_id=team)<>1 then raise exception 'T02 failed';end if;
 perform pg_temp.competition_actor(captain);
 for i in 2..10 loop
  select version into v from public.competition_teams where id=team;
  perform public.command_competition(gen_random_uuid(),jsonb_build_object('type','add_member','team_id',team,'version',v,'account_id',members[i]));
 end loop;
 begin
  select version into v from public.competition_teams where id=team;
  perform public.command_competition(gen_random_uuid(),jsonb_build_object('type','add_member','team_id',team,'version',v,'account_id',members[11]));
  raise exception 'T11 unexpectedly accepted';
 exception when others then if sqlerrm<>'TEAM_FULL' then raise;end if;end;
 perform public.command_competition(gen_random_uuid(),jsonb_build_object('type','appoint_captain','team_id',team,'version',v,'account_id',members[2]));
 if (select captain_id from public.competition_teams where id=team)<>members[2] then raise exception 'T17 failed';end if;
 perform pg_temp.competition_actor(host);
 perform public.command_competition(tour,jsonb_build_object('type','create_tournament','community_id',cid,'name','Verification Cup','scope','INTERNAL','format','SE'));
 perform public.command_competition(gen_random_uuid(),jsonb_build_object('type','publish','tournament_id',tour,'version',0));
 perform pg_temp.competition_actor(members[2]);
 response:=public.command_competition(gen_random_uuid(),jsonb_build_object('type','register_team','tournament_id',tour,'team_id',team));
 perform pg_temp.competition_actor(host);
 perform public.command_competition(gen_random_uuid(),jsonb_build_object('type','review_registration','tournament_id',tour,'version',1,'registration_id',response->>'registration_id','decision','approve'));
 if (select count(*) from public.competition_team_members where team_id=team)<>10 then raise exception 'R07 failed';end if;
 set constraints all immediate;
 raise notice 'Team/registration smoke complete; not a substitute for concurrency, Room or full 105-case coverage';
end $$;
rollback;
