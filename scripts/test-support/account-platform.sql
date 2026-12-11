-- Disposable local stand-ins for platform-managed roles, JWT helpers and metadata tables.
create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create schema storage; create schema extensions;
create table auth.users(id uuid primary key,email text,phone text,email_confirmed_at timestamptz,raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
create table auth.identities(id uuid primary key,user_id uuid references auth.users(id),provider text,identity_data jsonb default '{}');
create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text,name text,owner uuid,owner_id text,metadata jsonb);
alter table storage.objects enable row level security;
grant select,insert on storage.objects to authenticated;
create function auth.jwt() returns jsonb language sql stable as $$select coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,'{}'::jsonb)$$;
create function auth.uid() returns uuid language sql stable as $$select coalesce(auth.jwt()->>'sub',nullif(current_setting('request.jwt.claim.sub',true),''))::uuid$$;
create function storage.allow_any_operation(text[]) returns boolean language sql stable as $$select current_setting('storage.operation',true) = any($1)$$;
grant usage on schema auth,storage,public to anon,authenticated,service_role;
create publication supabase_realtime;
