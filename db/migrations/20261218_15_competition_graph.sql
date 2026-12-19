-- Pure deterministic graph compiler. Nodes are structural fixtures, never Games.
begin;
do $$ begin if current_user<>'postgres' then raise exception 'Reviewed postgres operator required';end if;end $$;
create function public.competition_graph(p_type text,p_count integer) returns jsonb
language plpgsql immutable set search_path=pg_catalog,public as $$
declare nodes jsonb:='[]'; groups jsonb:='[]'; initial jsonb:='[]'; sources jsonb:='[]';
 current_sources jsonb; next_sources jsonb; wb jsonb:='[]'; lower_sources jsonb; losers jsonb;
 n integer; width integer:=1; r integer:=0; i integer; j integer; k integer; g integer; size integer;
 offset_no integer:=0; qualifiers integer; id text; prefix text; a jsonb; b jsonb; final_id text;
 budget_nodes integer:=0; budget_width integer:=1;
begin
 if p_type is null or p_type not in ('SE','DE','GROUP_KNOCKOUT') or p_count is null or p_count<2
 then raise exception 'INVALID_GRAPH_INPUT'; end if;
 -- Operational budget: at most 2048 structural nodes per graph. JSONB array
 -- concatenation and repeated progression scans are quadratic; this bounds
 -- transaction work under the conservative global lock. Not a team product cap
 -- or a measured throughput guarantee; tune only after isolated load testing.
 if p_count>65536 then raise exception 'GRAPH_RESOURCE_LIMIT'; end if;
 if p_type='GROUP_KNOCKOUT' then
  g:=greatest(1,floor(p_count::numeric/4+0.5)::integer);
  for i in 1..g loop
   size:=p_count/g+case when i<=p_count%g then 1 else 0 end;
   budget_nodes:=budget_nodes+size*(size-1)/2;
  end loop;
  while budget_width<2*g loop budget_width:=budget_width*2;end loop;
  budget_nodes:=budget_nodes+budget_width-1;
 else
  while budget_width<p_count loop budget_width:=budget_width*2;end loop;
  budget_nodes:=case p_type when 'SE' then budget_width-1 else 2*budget_width-2 end;
 end if;
 if budget_nodes>2048 then raise exception 'GRAPH_RESOURCE_LIMIT: % nodes exceeds operational budget 2048',budget_nodes;end if;
 if p_type='GROUP_KNOCKOUT' then
  g:=greatest(1,floor(p_count::numeric/4+0.5)::integer);
  for i in 1..g loop
   size:=p_count/g+case when i<=p_count%g then 1 else 0 end;
   groups:=groups||jsonb_build_array(jsonb_build_object('id',i,'size',size,'offset',offset_no));
   for j in 1..size loop
    initial:=initial||jsonb_build_array(jsonb_build_object('kind','INITIAL','slot',offset_no+j,'group',i));
    for k in j+1..size loop
     id:=format('G%s-%s-%s',i,j,k);
     nodes:=nodes||jsonb_build_array(jsonb_build_object('id',id,'stage','GROUP','group',i,'sources',jsonb_build_array(
      jsonb_build_object('kind','INITIAL','slot',offset_no+j),jsonb_build_object('kind','INITIAL','slot',offset_no+k))));
    end loop;
   end loop;
   offset_no:=offset_no+size;
  end loop;
  -- Adjacent groups cross: A1/B2, B1/A2; odd last group has a deterministic pair.
  for i in 1..g loop
   j:=case when i%2=1 and i<g then i+1 when i%2=0 then i-1 else i end;
   sources:=sources||jsonb_build_array(jsonb_build_object('kind','GROUP_RANK','group',i,'rank',1),
    jsonb_build_object('kind','GROUP_RANK','group',j,'rank',2));
  end loop;
  n:=g*2; prefix:='K';
 else
  n:=p_count;prefix:='W';
  for i in 1..n loop
   a:=jsonb_build_object('kind','INITIAL','slot',i);
   sources:=sources||jsonb_build_array(a);initial:=initial||jsonb_build_array(a);
  end loop;
 end if;
 while width<n loop width:=width*2;end loop;
 -- Distribute each empty leaf against a real leaf; never BYE-vs-BYE initially.
 current_sources:='[]';j:=0;
 for i in 1..width/2 loop
  current_sources:=current_sources||jsonb_build_array(sources->j);j:=j+1;
  if i<=width-n then b:=jsonb_build_object('kind','BYE');
  else b:=sources->j;j:=j+1;end if;
  current_sources:=current_sources||jsonb_build_array(b);
 end loop;
 while jsonb_array_length(current_sources)>1 loop
  r:=r+1;next_sources:='[]';losers:='[]';
  for i in 0..jsonb_array_length(current_sources)/2-1 loop
   id:=format('%s%s-%s',prefix,r,i+1);
   nodes:=nodes||jsonb_build_array(jsonb_build_object('id',id,'stage',prefix,'sources',
    jsonb_build_array(current_sources->(2*i),current_sources->(2*i+1))));
   next_sources:=next_sources||jsonb_build_array(jsonb_build_object('kind','WINNER','match',id));
   losers:=losers||jsonb_build_array(jsonb_build_object('kind','LOSER','match',id));
  end loop;
  wb:=wb||jsonb_build_array(losers);current_sources:=next_sources;
 end loop;
 final_id:=current_sources->0->>'match';
 if p_type='DE' then
  if width=2 then lower_sources:=wb->0;
  else
   lower_sources:='[]';losers:=wb->0;
   for i in 0..jsonb_array_length(losers)/2-1 loop
    id:=format('L1-%s',i+1);
    nodes:=nodes||jsonb_build_array(jsonb_build_object('id',id,'stage','L','sources',jsonb_build_array(losers->(2*i),losers->(2*i+1))));
    lower_sources:=lower_sources||jsonb_build_array(jsonb_build_object('kind','WINNER','match',id));
   end loop;
   for k in 2..r loop
    next_sources:='[]';losers:=wb->(k-1);
    for i in 0..jsonb_array_length(lower_sources)-1 loop
     id:=format('L%s-%s',2*k-2,i+1);
     -- Reverse incoming WB losers to reduce immediate rematches.
     a:=losers->(jsonb_array_length(losers)-1-i);
     nodes:=nodes||jsonb_build_array(jsonb_build_object('id',id,'stage','L','sources',jsonb_build_array(lower_sources->i,a)));
     next_sources:=next_sources||jsonb_build_array(jsonb_build_object('kind','WINNER','match',id));
    end loop;
    lower_sources:=next_sources;
    if k<r then
     next_sources:='[]';
     for i in 0..jsonb_array_length(lower_sources)/2-1 loop
      id:=format('L%s-%s',2*k-1,i+1);
      nodes:=nodes||jsonb_build_array(jsonb_build_object('id',id,'stage','L','sources',jsonb_build_array(lower_sources->(2*i),lower_sources->(2*i+1))));
      next_sources:=next_sources||jsonb_build_array(jsonb_build_object('kind','WINNER','match',id));
     end loop;
     lower_sources:=next_sources;
    end if;
   end loop;
  end if;
  nodes:=nodes||jsonb_build_array(jsonb_build_object('id','GF','stage','FINAL','sources',jsonb_build_array(current_sources->0,lower_sources->0)));
  final_id:='GF';
 end if;
 return jsonb_build_object('format',p_type,'count',p_count,'initial',initial,'groups',groups,'nodes',nodes,'final',final_id);
end $$;
revoke all on function public.competition_graph(text,integer) from public,anon,authenticated,service_role;
commit;
