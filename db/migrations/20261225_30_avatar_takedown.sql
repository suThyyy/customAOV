begin;
-- Super Admin removes an uploaded avatar. Files can only be deleted through the Storage API, so the website deletes
-- the file first and then calls remove_account_avatar, which refuses while the file is still there.
create function public.can_remove_avatar(p_name text) returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select not public.huy9_is_anonymous_session() and coalesce(auth.jwt()->>'aal','')='aal2'
  and public.platform_role_of(auth.uid())='super_admin'
  and exists(select from public.profiles p where p.id::text=split_part(p_name,'/',1) and public.platform_role_of(p.id)<>'super_admin')
$$;

-- The Storage API has to see a file before it can delete it.
create policy "Avatar super admin lists" on storage.objects for select to authenticated
 using (bucket_id='avatars' and public.can_remove_avatar(name));
create policy "Avatar super admin deletes" on storage.objects for delete to authenticated
 using (bucket_id='avatars' and public.can_remove_avatar(name));

create function public.remove_account_avatar(p_target uuid,p_expected text,p_reason text) returns void
language plpgsql security definer set search_path=pg_catalog,public as $$
declare me uuid:=public.require_super_admin(); why text:=public.platform_reason(p_reason);
begin
 perform public.platform_target(me,p_target);
 if p_expected is null or p_expected not like 'upload:'||p_target||'/%' then raise exception 'invalid_input'; end if;
 if (select avatar_url from public.profiles where id=p_target) is distinct from p_expected then raise exception 'avatar_changed'; end if;
 if exists(select from storage.objects where bucket_id='avatars' and name=substr(p_expected,8)) then raise exception 'avatar_file_exists'; end if;
 update public.profiles set avatar_url=null where id=p_target;
 perform public.platform_log(me,'acc','Gỡ ảnh đại diện của '||public.platform_name(p_target),'account',p_target::text,'Ảnh tự tải','Ảnh mặc định',why);
 perform public.platform_notify(p_target,'restriction','Ảnh đại diện của bạn đã bị gỡ','Lý do: '||why);
end $$;

revoke all on function public.can_remove_avatar(text),public.remove_account_avatar(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.can_remove_avatar(text),public.remove_account_avatar(uuid,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
