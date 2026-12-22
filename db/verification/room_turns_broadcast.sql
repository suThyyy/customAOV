-- Disposable local or isolated Supabase DEV only. Never run on shared data.
-- Select postgres. In the SQL Editor buffer only, immediately after BEGIN add
-- SET LOCAL customaov.test_database = 'isolated';
-- Run the entire buffer through ROLLBACK in one request. Do not save the SET.
begin;
do $test$
declare
 actor uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); batch uuid:=gen_random_uuid();
 res jsonb; guests jsonb; lineup jsonb; state jsonb; signal jsonb; frame jsonb;
 draft uuid; token uuid; v bigint; ordered_ids uuid[]; actual_ids uuid[];
begin
 if current_user<>'postgres' then raise exception 'Select the postgres role for this fixture'; end if;
 if current_setting('customaov.test_database',true) is distinct from 'isolated'
 then raise exception 'Confirm disposable DEV with SET LOCAL customaov.test_database immediately after BEGIN'; end if;
 -- The profile trigger otherwise uses the email prefix (the private actor UUID)
 -- as the public display name. Keep those values distinct for the leak check.
 insert into auth.users(id,email,raw_user_meta_data)
 values(actor,actor::text||'@example.invalid',jsonb_build_object('display_name','Host OBS'));
 perform public.assign_platform_role(actor,'admin','isolated acceptance','Local Room test');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 set local role authenticated;
 res:=public.create_room_v2(rid,'Thử nghiệm','COMPETITIVE',3,'private','fun','random');
 v:=(res->>'version')::bigint;
 begin
  perform public.add_room_batch_v2(rid,v,gen_random_uuid(),'[{"name":"An"},{"name":""}]');
  raise exception 'invalid batch accepted';
 exception when others then if sqlerrm not like 'Dòng 2:%' then raise; end if;
 end;
 select jsonb_agg(jsonb_build_object('name','Guest '||i) order by i) into guests from generate_series(1,13) i;
 res:=public.add_room_batch_v2(rid,v,batch,guests);
 if (public.add_room_batch_v2(rid,v,batch,guests)->>'replayed')::boolean is not true then raise exception 'batch replay'; end if;
 state:=public.read_room_state_v2(rid);
 select array_agg((x->>'member_id')::uuid order by (x->>'queue_seq')::bigint) into ordered_ids from jsonb_array_elements(state->'queue') x;
 if cardinality(ordered_ids) is distinct from 14 then raise exception 'batch size'; end if;
 for i in 1..2 loop
  res:=public.prepare_game_v2(rid,(res->>'version')::bigint,gen_random_uuid());
  draft:=(res->>'preparation_id')::uuid;
  select jsonb_agg(jsonb_build_object('member_id',ordered_ids[j],'team',case when j<6 then 'a' else 'b' end,'skill_mode','random'))
   into lineup from generate_series(1,10) j;
  res:=public.save_preparation_lineup_v2(rid,(res->>'version')::bigint,gen_random_uuid(),draft,lineup);
  res:=public.start_game_v2(rid,(res->>'version')::bigint,gen_random_uuid(),draft);
  res:=public.confirm_game_result_v2(rid,(res->>'version')::bigint,gen_random_uuid(),(res->>'game_id')::uuid,null,'a',true);
 end loop;
 signal:=public.control_broadcast(rid,'preview','win',0,null);
 frame:=signal->'preview';
 if jsonb_typeof(frame) is distinct from 'object' then raise exception 'OBS: missing win preview'; end if;
 if frame::text ~* 'member_id|invite|queue|lobby|account_id|reason'
 then raise exception 'OBS: private field in preview'; end if;
 if strpos(frame::text,actor::text)>0 then raise exception 'OBS: private actor UUID in preview'; end if;
 if frame->>'blue' is distinct from '2' or frame->>'red' is distinct from '0'
 then raise exception 'OBS: expected 2-0 after two confirmed games'; end if;
 if jsonb_array_length(frame->'players') is distinct from 10
    or not (frame->'players' @> '[{"name":"Host OBS","side":"a"}]'::jsonb)
 then raise exception 'OBS: expected ten starters including Host OBS on side a'; end if;
 signal:=public.control_broadcast(rid,'publish','win',0,frame);
 token:=(signal->>'link')::uuid;
 perform public.control_broadcast(rid,'preview','break',1,null);
 set local role anon;
 if public.read_broadcast(token) is distinct from frame then raise exception 'preview leaked'; end if;
 set local role authenticated;
 perform public.control_broadcast(rid,'revoke','win',1,null);
 set local role anon;
 if public.read_broadcast(token) is not null then raise exception 'link still readable'; end if;
 set local role authenticated;
 perform public.rotate_series_fifo_v2(rid,(res->>'version')::bigint,gen_random_uuid());
 state:=public.read_room_state_v2(rid);
 select array_agg((x->>'member_id')::uuid order by (x->>'slot')::int) into actual_ids from jsonb_array_elements(state->'currentPlayers') x;
 if actual_ids is distinct from (ordered_ids[11:14]||ordered_ids[1:6]) or jsonb_array_length(state->'games')<>2
 then raise exception 'incorrect rotation'; end if;
 reset role;
end $test$;
select 'PASS' as runtime_status;
rollback;
