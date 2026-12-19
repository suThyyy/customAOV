-- Run only AFTER migrations in an isolated review database. No persistent writes.
-- Exercises the actual SQL compiler through complete graph simulations, X=2..32.
begin;
create temporary table competition_graph_test_results(format text,teams integer,seed integer,decisions integer,nodes integer,outcome_hash text);
do $$
declare fmt text;x integer;seed integer;graph jsonb;done jsonb;node jsonb;src jsonb;pair jsonb;
 outcome jsonb; winner integer;loser integer;av integer;bv integer;counted integer;previous integer;
 slot integer;group_offset integer;group_size integer;qualified integer;expected integer;
begin
 foreach fmt in array array['SE','DE','GROUP_KNOCKOUT'] loop
  for x in 2..32 loop
   for seed in 0..3 loop
    graph:=public.competition_graph(fmt,x);done:='{}';counted:=0;
    if graph is distinct from public.competition_graph(fmt,x) then raise exception 'B11 determinism';end if;
    if jsonb_array_length(graph->'initial')<>x then raise exception 'initial coverage';end if;
    loop
     select count(*) into previous from jsonb_object_keys(done);
     for node in select * from jsonb_array_elements(graph->'nodes') loop
      if done ? (node->>'id') then continue;end if;
      pair:='[]';
      for src in select * from jsonb_array_elements(node->'sources') loop
       case src->>'kind'
        when 'INITIAL' then pair:=pair||jsonb_build_array((src->>'slot')::integer);
        when 'BYE' then pair:=pair||jsonb_build_array(null);
        when 'WINNER' then
         if not done ? (src->>'match') then exit;end if;
         pair:=pair||jsonb_build_array(done->(src->>'match')->'winner');
        when 'LOSER' then
         if not done ? (src->>'match') then exit;end if;
         pair:=pair||jsonb_build_array(done->(src->>'match')->'loser');
        when 'GROUP_RANK' then
         if exists(select from jsonb_array_elements(graph->'nodes') g where g->>'group'=src->>'group' and not done ? (g->>'id')) then exit;end if;
         select (g->>'offset')::integer,(g->>'size')::integer into group_offset,group_size
          from jsonb_array_elements(graph->'groups') g where g->>'id'=src->>'group';
         pair:=pair||jsonb_build_array(group_offset+(src->>'rank')::integer);
        else raise exception 'unknown source';
       end case;
      end loop;
      if jsonb_array_length(pair)<>2 then continue;end if;
      av:=(pair->>0)::integer;bv:=(pair->>1)::integer;
      if av=bv and av is not null then raise exception 'self match %, %, %',fmt,x,node;end if;
      if av is not null and bv is not null then
       counted:=counted+1;
       if ( case seed when 0 then true when 1 then false
        when 2 then counted%2=0 else get_byte(decode(md5(node->>'id'),'hex'),0)%2=0 end)
       then winner:=av;loser:=bv;else winner:=bv;loser:=av;end if;
      else winner:=coalesce(av,bv);loser:=null;end if;
      done:=done||jsonb_build_object(node->>'id',jsonb_build_object('winner',winner,'loser',loser));
     end loop;
     exit when (select count(*) from jsonb_object_keys(done))=jsonb_array_length(graph->'nodes');
     if previous=(select count(*) from jsonb_object_keys(done)) then raise exception 'cycle/unreachable %, %, %',fmt,x,seed;end if;
    end loop;
    if done->(graph->>'final')->>'winner' is null then raise exception 'no champion';end if;
    if fmt='SE' then expected:=x-1;
    elsif fmt='DE' then expected:=2*x-2;
    else
     select sum((g->>'size')::integer*((g->>'size')::integer-1)/2)::integer into expected from jsonb_array_elements(graph->'groups') g;
     expected:=expected+2*jsonb_array_length(graph->'groups')-1;
    end if;
    if counted<>expected then raise exception 'series count %, %, actual %, expected %',fmt,x,counted,expected;end if;
    insert into competition_graph_test_results values(fmt,x,seed,counted,jsonb_array_length(graph->'nodes'),md5(done::text));
   end loop;
  end loop;
 end loop;
end $$;
do $$ begin
 if exists(select from competition_graph_test_results where teams>=4 group by format,teams having count(distinct outcome_hash)<3)
 then raise exception 'Outcome patterns did not exercise distinct branches';end if;
 perform public.competition_graph('SE',64);
 begin
  perform public.competition_graph('DE',65536);
  raise exception 'Resource guard missing';
 exception when others then if sqlerrm not like 'GRAPH_RESOURCE_LIMIT%' then raise;end if;end;
end $$;
select format,count(*) as simulations,min(teams),max(teams) from competition_graph_test_results group by format;
rollback;
