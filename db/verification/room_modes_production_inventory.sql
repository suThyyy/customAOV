-- READ ONLY catalog export. Select the approved project in Dashboard first.
-- No account rows, Room rows, credentials, migration statement bodies or settings.
-- Export result sets privately as JSON; do not commit Production exports.
begin transaction read only;
select version() as postgres_version, current_database() as database_name,
 current_user as inspected_as, current_setting('transaction_read_only') as read_only;

select n.nspname,c.relname,c.relkind,c.oid,c.relowner::regrole::text as owner,
 c.relrowsecurity,c.relforcerowsecurity,c.relreplident,c.relacl::text,
 c.reltuples as estimated_rows,pg_total_relation_size(c.oid) as total_bytes
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relkind in ('r','p','S') order by c.relname;

select c.relname,a.attnum,a.attname,format_type(a.atttypid,a.atttypmod) as type,
 a.attnotnull,a.attidentity,a.attgenerated,a.attacl::text,
 pg_get_expr(d.adbin,d.adrelid) as default_expression
from pg_attribute a join pg_class c on c.oid=a.attrelid
join pg_namespace n on n.oid=c.relnamespace
left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum
where n.nspname='public' and c.relkind in ('r','p') and a.attnum>0 and not a.attisdropped
order by c.relname,a.attnum;

select conrelid::regclass::text as relation,conname,contype,convalidated,
 condeferrable,condeferred,pg_get_constraintdef(oid,true) as definition
from pg_constraint where connamespace='public'::regnamespace order by conrelid,conname;
select i.indrelid::regclass::text as relation,i.indexrelid::regclass::text as index,
 i.indisvalid,i.indisready,pg_get_indexdef(i.indexrelid) as definition
from pg_index i join pg_class c on c.oid=i.indrelid
where c.relnamespace='public'::regnamespace order by i.indrelid,i.indexrelid;
select t.tgrelid::regclass::text as relation,t.tgname,t.tgenabled,t.tgisinternal,
 t.tgfoid::regprocedure::text as function,pg_get_triggerdef(t.oid,true) as definition
from pg_trigger t join pg_class c on c.oid=t.tgrelid
where c.relnamespace='public'::regnamespace order by t.tgrelid,t.tgname;

-- Exact bytes plus explicit signature, OID, owner, ACL, config and language.
-- Include private helpers: auditing only public RPC names misses bypass paths.
select p.oid,p.oid::regprocedure::text as signature,l.lanname,
 p.proowner::regrole::text as owner,p.prosecdef,p.provolatile,p.proconfig,p.proacl::text,
 pg_get_function_arguments(p.oid) as arguments,pg_get_function_result(p.oid) as returns,
 md5(p.prosrc) as source_md5,octet_length(p.prosrc) as source_bytes,
 replace(encode(convert_to(p.prosrc,'UTF8'),'base64'),E'\n','') as source_utf8_base64,
 replace(encode(convert_to(pg_get_functiondef(p.oid),'UTF8'),'base64'),E'\n','') as definition_utf8_base64,
 has_function_privilege('anon',p.oid,'EXECUTE') as anon_execute,
 has_function_privilege('authenticated',p.oid,'EXECUTE') as authenticated_execute,
 has_function_privilege('service_role',p.oid,'EXECUTE') as service_execute
from pg_proc p join pg_language l on l.oid=p.prolang
where p.pronamespace='public'::regnamespace and p.prokind='f'
order by p.oid::regprocedure::text;

select schemaname,tablename,policyname,permissive,roles,cmd,qual,with_check
from pg_policies where schemaname='public' order by tablename,policyname;
select n.nspname,n.nspowner::regrole::text as owner,n.nspacl::text
from pg_namespace n where n.nspname in ('public','auth','extensions','supabase_migrations');
select defaclrole::regrole::text,defaclnamespace::regnamespace::text,defaclobjtype,defaclacl::text
from pg_default_acl;
select roleid::regrole::text as granted_role,member::regrole::text as member,admin_option
from pg_auth_members;
select n.nspname,r.role_name,has_schema_privilege(r.role_name,n.oid,'CREATE') as can_create,
 has_schema_privilege(r.role_name,n.oid,'USAGE') as can_use
from pg_namespace n cross join (values ('anon'),('authenticated'),('service_role')) r(role_name)
where n.nspname in ('public','extensions');
select c.relname,r.role_name,
 has_table_privilege(r.role_name,c.oid,'SELECT') as can_select,
 has_table_privilege(r.role_name,c.oid,'INSERT,UPDATE,DELETE,TRUNCATE') as can_write,
 has_any_column_privilege(r.role_name,c.oid,'INSERT,UPDATE') as column_write
from pg_class c cross join (values ('anon'),('authenticated'),('service_role')) r(role_name)
where c.relnamespace='public'::regnamespace and c.relkind in ('r','p');
select c.relname,r.role_name,has_sequence_privilege(r.role_name,c.oid,'USAGE,SELECT,UPDATE') as sequence_access
from pg_class c cross join (values ('anon'),('authenticated'),('service_role')) r(role_name)
where c.relnamespace='public'::regnamespace and c.relkind='S';
select pubname,puballtables,pubinsert,pubupdate,pubdelete,pubtruncate from pg_publication;
select * from pg_publication_tables order by pubname,schemaname,tablename;
select extname,extversion,extnamespace::regnamespace::text from pg_extension;
select p.oid::regprocedure::text as signature,p.proowner::regrole::text as owner,
 p.prosecdef,p.proconfig,p.proacl::text
from pg_proc p where p.pronamespace in
 (select oid from pg_namespace where nspname in ('auth','extensions'))
 and p.proname in ('uid','role','jwt','digest','gen_random_bytes');
-- Inventory tracking columns first; do not blindly query a missing history table.
select table_schema,table_name,column_name,data_type from information_schema.columns
where table_schema='supabase_migrations' order by table_name,ordinal_position;
rollback;
