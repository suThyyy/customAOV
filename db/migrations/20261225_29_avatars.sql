begin;
-- Avatars other people can see. profiles.avatar_url holds a code, never a link chosen by the user:
--   avatar:<name>                 picture shipped with the website
--   upload:<user id>/<uuid>.jpg   file in the avatars bucket, always in the owner's folder
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('avatars','avatars',true,204800,array['image/jpeg']);

create function public.can_upload_avatar(p_name text) returns boolean
language sql stable security definer set search_path=pg_catalog,public as $$
 select auth.uid() is not null and not coalesce((auth.jwt()->>'is_anonymous')::boolean,false)
  and p_name ~ ('^'||auth.uid()||'/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}[.]jpg$')
  and (public.account_restriction(auth.uid())).kind is distinct from 'lock'
  and not public.maintenance_active()
  -- The website keeps one file per person; the rest is room for retries.
  and (select count(*) from storage.objects o where o.bucket_id='avatars' and o.name like auth.uid()||'/%')<5
$$;

create policy "Avatar owner uploads" on storage.objects for insert to authenticated
 with check (bucket_id='avatars' and public.can_upload_avatar(name));
create policy "Avatar owner lists" on storage.objects for select to authenticated
 using (bucket_id='avatars' and name like (select auth.uid())||'/%');
create policy "Avatar owner deletes" on storage.objects for delete to authenticated
 using (bucket_id='avatars' and name like (select auth.uid())||'/%');

-- {"<user id>": "<code>"}. Anything that is not a code above is left out, and so is the upload of a locked account.
create function public.read_avatars(p_users uuid[]) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin
 if coalesce(cardinality(p_users),0)>200 then raise exception 'too_many' using errcode='22023'; end if;
 return coalesce((select jsonb_object_agg(p.id,p.avatar_url) from public.profiles p
  where p.id=any(p_users) and (p.avatar_url ~ '^avatar:[a-z0-9-]{1,40}$'
   or p.avatar_url ~ ('^upload:'||p.id||'/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}[.]jpg$')
    and (public.account_restriction(p.id)).kind is distinct from 'lock')),'{}');
end $$;

revoke all on function public.can_upload_avatar(text),public.read_avatars(uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.can_upload_avatar(text) to authenticated;
grant execute on function public.read_avatars(uuid[]) to anon,authenticated;
notify pgrst,'reload schema';
commit;
