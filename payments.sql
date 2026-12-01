-- ============================================================================
-- Global AutoBay — payments.sql (marketplace bank-wire escrow flow)
-- ----------------------------------------------------------------------------
-- Run this ONCE in the Supabase SQL Editor, AFTER profiles-fix.sql
-- (it reuses the public.owns_shop(uuid) / public.is_admin() helpers from
-- schema.sql, and the API-role grants from profiles-fix.sql).
--
-- WHAT THIS ADDS — the marketplace-standard payout flow the owner approved
-- (same shape as Shopify / Amazon / Alibaba):
--   1. public.shop_payouts — the bank account each SELLER gets paid into.
--      Collected as the LAST step of shop registration. Kept in its own
--      table on purpose: public.shops is publicly readable for Approved
--      shops, and bank details must NEVER be visible to visitors.
--   2. Platform receiving-bank fields on public.platform_settings
--      (bank_name / account_title / account_iban). Buyers are shown these
--      at checkout when they pick "Bank Wire Escrow" — the settings row is
--      already publicly readable, which is exactly what a display field
--      needs. All three start NULL: the OWNER fills them in himself in
--      the Supabase Table Editor (platform_settings row id = 1).
--   3. Two timestamps on public.orders — see ORDER LIFECYCLE below.
--
-- ORDER LIFECYCLE — NO enum change. The existing public.order_status
-- values ('escrow_held', 'released_to_seller', 'completed', 'refunded',
-- 'disputed') already cover the whole flow, so instead of a new status
-- value the "buyer's wire verified" step is recorded as a timestamp:
--   * order inserted by checkout          → status 'escrow_held',
--                                           payment_verified_at NULL
--                                           (= awaiting payment)
--   * admin clicks "Mark Payment Received"→ payment_verified_at = now()
--                                           (status stays 'escrow_held':
--                                           money verified, still held)
--   * admin clicks "Release Payout"       → status 'released_to_seller',
--                                           payout_released_at = now()
--   * 'completed' / 'refunded' / 'disputed' keep their existing meaning.
-- The commission / seller_payout figures themselves are still computed by
-- the prepare_order trigger at insert time — nothing here touches money
-- maths.
--
-- SECURITY: shop_payouts has RLS enabled and its ONLY policies are
-- owner-or-admin. There is deliberately NO anon grant and NO public
-- policy on this table — a visitor cannot read any row, ever. Grants go
-- only to `authenticated` (RLS still decides the rows) and `service_role`.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. SHOP PAYOUTS — one row per shop: where that seller's money goes.
-- ----------------------------------------------------------------------------
create table if not exists public.shop_payouts (
    shop_id        uuid primary key references public.shops (id) on delete cascade,
    bank_name      text not null,
    account_title  text not null,
    account_number text not null,  -- account number or IBAN, as the seller typed it
    created_at     timestamptz not null default now(),
    updated_at     timestamptz not null default now()
);

alter table public.shop_payouts enable row level security;

-- Keep updated_at fresh on edits (helper already exists in schema.sql).
drop trigger if exists trg_shop_payouts_touch on public.shop_payouts;
create trigger trg_shop_payouts_touch
    before update on public.shop_payouts
    for each row execute function public.touch_updated_at();

-- Only the shop's OWNER or an ADMIN may see / create / change the row.
drop policy if exists "payouts_select_owner_or_admin" on public.shop_payouts;
create policy "payouts_select_owner_or_admin" on public.shop_payouts
    for select using (public.owns_shop(shop_id) or public.is_admin());

drop policy if exists "payouts_insert_owner_or_admin" on public.shop_payouts;
create policy "payouts_insert_owner_or_admin" on public.shop_payouts
    for insert with check (public.owns_shop(shop_id) or public.is_admin());

drop policy if exists "payouts_update_owner_or_admin" on public.shop_payouts;
create policy "payouts_update_owner_or_admin" on public.shop_payouts
    for update using (public.owns_shop(shop_id) or public.is_admin())
    with check (public.owns_shop(shop_id) or public.is_admin());

-- API access for the table itself (RLS above remains the row boundary).
-- Deliberately NOT granted to anon — bank details are never public.
grant select, insert, update on public.shop_payouts to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. PLATFORM RECEIVING BANK — shown to buyers at checkout (Bank Wire).
--    Nullable on purpose: the owner fills these in the Table Editor.
-- ----------------------------------------------------------------------------
alter table public.platform_settings
    add column if not exists bank_name     text,
    add column if not exists account_title text,
    add column if not exists account_iban  text;

-- ----------------------------------------------------------------------------
-- 3. ORDER ESCROW TIMESTAMPS — the "paid verified" + "payout released"
--    steps of the lifecycle described in the header. No enum change.
-- ----------------------------------------------------------------------------
alter table public.orders
    add column if not exists payment_verified_at timestamptz,
    add column if not exists payout_released_at  timestamptz;

-- ----------------------------------------------------------------------------
-- 4. Refresh PostgREST's schema cache so the new table/columns appear.
-- ----------------------------------------------------------------------------
notify pgrst, 'reload schema';
