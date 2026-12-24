begin;
-- The "Phát sóng OBS" switch for broadcast v2. HIDE, REVOKE_LINK and END stay available while it is off.
create function public.guard_broadcast_v2_feature() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if not public.platform_feature('obs') then raise exception 'FEATURE_OFF'; end if;
 return new;
end $$;
create trigger platform_broadcast_v2_feature before insert or update on public.broadcast_v2_channels
 for each row when (new.presentation is not null) execute function public.guard_broadcast_v2_feature();

-- Switching off hides what is on air. The revision moves so that open overlays do not answer "unchanged".
create function public.hide_broadcast_v2_when_off() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 -- Every active channel, not only those on air: this waits for a publish that is still committing.
 update public.broadcast_v2_channels set revision=revision+(presentation is not null)::integer,presentation=null
 where status='active';
 return null;
end $$;
create trigger platform_broadcast_v2_off after update on public.app_settings for each row
 when (new.key='settings' and (new.value->>'obs')::boolean is false and (old.value->>'obs')::boolean is distinct from false)
 execute function public.hide_broadcast_v2_when_off();

update public.broadcast_v2_channels set revision=revision+1,presentation=null
where presentation is not null and not public.platform_feature('obs');

revoke all on function public.guard_broadcast_v2_feature(),public.hide_broadcast_v2_when_off()
 from public,anon,authenticated,service_role;
commit;
