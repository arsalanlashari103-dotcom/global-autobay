-- ============================================================================
-- Global AutoBay — admin_gate table (sign-in + admin-code gate)
-- ----------------------------------------------------------------------------
-- Run this ONCE in the Supabase SQL Editor, AFTER schema.sql has been run
-- (it reuses the public.is_admin() helper defined there).
--
-- Holds ONE row (id = 1): the SHA-256 hash of the owner's 6-digit admin
-- code. The plain code is never stored — the app hashes it in the browser
-- (crypto.subtle) before insert/compare. The row is created from inside
-- the app the first time the admin opens the Super Admin view and sets
-- the code, so this script only creates the table + security rules.
--
-- RLS: only accounts whose profiles.role = 'admin' (public.is_admin())
-- may read, create or change the row. Everyone else — including other
-- signed-in users — cannot see that a code exists.
-- ============================================================================

create table if not exists public.admin_gate (
    id         int primary key check (id = 1),  -- singleton: only row id 1
    code_hash  text not null,                   -- SHA-256 hex of the 6-digit code
    created_at timestamptz not null default now()
);

alter table public.admin_gate enable row level security;

drop policy if exists "admin_gate_select_admin" on public.admin_gate;
create policy "admin_gate_select_admin" on public.admin_gate
    for select using (public.is_admin());

drop policy if exists "admin_gate_insert_admin" on public.admin_gate;
create policy "admin_gate_insert_admin" on public.admin_gate
    for insert with check (public.is_admin());

drop policy if exists "admin_gate_update_admin" on public.admin_gate;
create policy "admin_gate_update_admin" on public.admin_gate
    for update using (public.is_admin()) with check (public.is_admin());
