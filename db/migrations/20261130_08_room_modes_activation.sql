-- Local activation / separate Production approval required for this file.
begin;
do $$ begin
 if exists(select from public.game_roster_snapshots where not sealed)
  or to_regprocedure('public.confirm_game_result_v2(uuid,bigint,uuid,uuid,text,text,boolean)') is null
  or has_function_privilege('authenticated','public.room_v2_lock(uuid,bigint)','EXECUTE') then
  raise exception 'V2 contract/security readiness check failed';
 end if;
end $$;
update public.room_modes_release set create_enabled=true,operate_enabled=true,results_locked=true;
notify pgrst, 'reload schema';
commit;
