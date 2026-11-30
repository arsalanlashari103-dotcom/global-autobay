-- ============================================================================
-- Global AutoBay — profiles-fix.sql
-- ----------------------------------------------------------------------------
-- Run this ONCE in the Supabase SQL Editor (project "AutoBay Marketplace").
-- It fixes the live bug: a signed-in admin (profiles.role = 'admin') is told
-- "This account is not an admin." by the app, even though the SQL Editor
-- shows the row correctly.
--
-- ROOT CAUSE: schema.sql and admin-gate.sql contain NO grant statements at
-- all. They rely on Supabase's default privileges to give the API roles
-- (anon / authenticated) access to the tables. In this project those default
-- grants are not in effect for the installed tables, so EVERY PostgREST
-- table read fails with a permission error — while Auth and the SQL Editor
-- (which bypass the API roles) keep working. The app swallows those read
-- errors: the loaders keep the built-in demo data, and the admin gate's
-- profile fetch returns an error, leaves role = null, and reports
-- "This account is not an admin."
--
-- WHAT THIS FILE DOES (all idempotent, safe to re-run):
--   1. Grants the API roles the standard Supabase table/sequence/function
--      access on schema public. This does NOT weaken security: Row Level
--      Security stays enabled on every table and remains the row-level
--      boundary — a grant only lets a role REACH the table, the policies
--      still decide which rows it may see or change. Anonymous users gain
--      nothing beyond what the existing policies already allow.
--   2. Makes the same grants the default for future tables in public.
--   3. Re-asserts the two role-helper functions exactly as in schema.sql
--      (SECURITY DEFINER + fixed search_path), in case the live copies
--      differ from the file.
--   4. Re-asserts the profiles own-row SELECT policy (a signed-in user can
--      read his own profile row; admins can read all). Nothing else about
--      profiles RLS changes.
--   5. Asks PostgREST to reload its schema cache.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Standard Supabase API-role access (RLS still decides the rows)
-- ----------------------------------------------------------------------------
grant usage on schema public to anon, authenticated, service_role;

grant select, insert, update, delete
    on all tables in schema public
    to anon, authenticated, service_role;

grant usage, select
    on all sequences in schema public
    to anon, authenticated, service_role;

grant execute
    on all functions in schema public
    to anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. Same treatment for tables created in public from now on
-- ----------------------------------------------------------------------------
alter default privileges in schema public
    grant select, insert, update, delete on tables to anon, authenticated, service_role;
alter default privileges in schema public
    grant usage, select on sequences to anon, authenticated, service_role;
alter default privileges in schema public
    grant execute on functions to anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 3. Role helpers — identical to schema.sql (SECURITY DEFINER, safe path)
-- ----------------------------------------------------------------------------
create or replace function public.current_user_role()
returns public.user_role
language sql stable security definer set search_path = public
as $$
    select role from public.profiles where id = auth.uid()
$$;

create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
    select coalesce(public.current_user_role() = 'admin', false)
$$;

-- ----------------------------------------------------------------------------
-- 4. Profiles SELECT policy — own row for any signed-in user, all rows for
--    admins. (The UPDATE policy from schema.sql is left untouched.)
-- ----------------------------------------------------------------------------
drop policy if exists "profiles_select_own_or_admin" on public.profiles;
create policy "profiles_select_own_or_admin" on public.profiles
    for select using (id = auth.uid() or public.is_admin());

-- ----------------------------------------------------------------------------
-- 5. Refresh PostgREST's schema cache so the grants/policies take effect
-- ----------------------------------------------------------------------------
notify pgrst, 'reload schema';
