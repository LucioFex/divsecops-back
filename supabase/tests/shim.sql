-- Lo mínimo de Supabase para probar las migraciones en un Postgres pelado.
create role anon nologin; create role authenticated nologin;
create schema auth; create schema storage;
create table auth.users (id uuid primary key, email text, raw_app_meta_data jsonb default '{}', raw_user_meta_data jsonb default '{}');
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true),''),'{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select nullif(auth.jwt()->>'sub','')::uuid $$;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant usage on schema auth, public, storage to anon, authenticated;
-- Como este proyecto: grants por defecto en tablas nuevas de public (la migración los saca).
alter default privileges in schema public grant all on tables to anon, authenticated;
grant select, insert, update, delete on storage.objects to anon, authenticated;
