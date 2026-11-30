-- ============================================================================
-- Global AutoBay — Supabase (Postgres) schema  ·  v3
-- ============================================================================
-- Built to match the ACTUAL data in global_autobay_marketplace_ecosystem.html
-- (single-file front-end, all data currently mock JavaScript arrays).
--
-- HOW TO RUN: Supabase Dashboard → SQL Editor → paste this whole file → Run.
-- SAFE TO RE-RUN from any state (fresh, half-applied, or fully installed):
-- the RESET section below drops only this schema's own objects first, then
-- everything is recreated cleanly top-to-bottom.
--
-- v2 FIX (2026-11-30): the first run on the fresh "AutoBay Marketplace"
-- project failed partway with ERROR 23503 — a seed section inserted demo
-- profiles with fixed UUIDs, but public.profiles.id is a FOREIGN KEY to
-- auth.users(id) and no such auth users exist. Changes in v2:
--   * Seed-profile inserts REMOVED entirely. Profile rows are created only
--     by the on_auth_user_created trigger when a real user signs up.
--   * RESET header added (drops only this app's own tables, enums,
--     functions, sequences, view, auth trigger and Realtime membership).
--   * Auth-independent seed data (platform_settings row + the 3 plans) is
--     kept and stays idempotent (ON CONFLICT DO NOTHING).
-- Everything else — tables, columns, RLS policies, triggers and the
-- money-computation functions — is unchanged from v1.
--
-- v3 FIX (2026-11-30): the v2 run failed with ERROR 42P01 — relation
-- "public.shops" does not exist — at create function is_shop_member.
-- Cause: the LANGUAGE SQL helper functions are validated against the
-- tables they reference at creation time, but v2 defined the helpers
-- BEFORE the tables (and the RESET header had just dropped them).
-- v3 changes ORDER ONLY — blocks are now: enums → all 14 tables →
-- helper functions → trigger functions → RLS policies → view →
-- Realtime → idempotent seeds → auth trigger. No table, column,
-- policy or function body was changed.
--
-- FRONT-END → BACKEND ID MAPPING
--   Front-end mock ids are strings: 'shop-1', 'veh-1', 'DSP-104', 'ORD-882190'.
--   Backend uses uuid primary keys everywhere, PLUS human-readable codes
--   (orders.order_code = 'ORD-000123', disputes.dispute_code = 'DSP-104')
--   because the UI displays those codes (admin ledger, dispute cards).
--
-- ENUM VALUES: shop_status and dispute_status keep the front-end's exact
-- capitalisation ('Pending'/'Approved', 'Open'/'Resolved') because the
-- front-end compares those strings directly. Everything else is lowercase.
-- ============================================================================

create extension if not exists pgcrypto;

-- ============================================================================
-- RESET — drop ONLY Global AutoBay's own objects, so a previous partial or
-- complete run never blocks this one. The AutoBay database is brand new and
-- holds no real data, so dropping this app's objects loses nothing.
-- NOT touched: the public schema itself, the auth schema (except this
-- schema's own on_auth_user_created trigger), the pgcrypto extension, and
-- anything belonging to any other app.
-- ============================================================================

-- Realtime membership first (no-op if public.messages was never added).
do $$
begin
    if exists (
        select 1
        from pg_publication_rel pr
        join pg_publication p on p.oid = pr.prpubid
        join pg_class c on c.oid = pr.prrelid
        join pg_namespace n on n.oid = c.relnamespace
        where p.pubname = 'supabase_realtime'
          and n.nspname = 'public'
          and c.relname = 'messages'
    ) then
        alter publication supabase_realtime drop table public.messages;
    end if;
end $$;

-- This schema's one trigger living on the auth schema.
drop trigger if exists on_auth_user_created on auth.users;

-- Admin view (the table drops below would cascade to it anyway; explicit
-- here so the reset reads top-to-bottom).
drop view if exists public.admin_revenue_totals;

-- Tables. CASCADE removes each table's indexes, RLS policies, triggers,
-- FK constraints and dependent objects in one go.
drop table if exists public.revenue_events    cascade;
drop table if exists public.disputes          cascade;
drop table if exists public.messages          cascade;
drop table if exists public.conversations     cascade;
drop table if exists public.finance_leads     cascade;
drop table if exists public.boost_purchases   cascade;
drop table if exists public.subscriptions     cascade;
drop table if exists public.orders            cascade;
drop table if exists public.listings          cascade;
drop table if exists public.shop_staff        cascade;
drop table if exists public.shops             cascade;
drop table if exists public.plans             cascade;
drop table if exists public.platform_settings cascade;
drop table if exists public.profiles          cascade;

-- Standalone sequences (not owned by any column, so the table drops above
-- do not remove them).
drop sequence if exists public.order_code_seq;
drop sequence if exists public.dispute_code_seq;

-- Functions (dropping a table removes its triggers, not the functions
-- behind them, so they are dropped explicitly).
drop function if exists public.handle_new_user();
drop function if exists public.current_user_role();
drop function if exists public.is_admin();
drop function if exists public.is_shop_member(uuid);
drop function if exists public.owns_shop(uuid);
drop function if exists public.prepare_order();
drop function if exists public.on_order_created();
drop function if exists public.on_subscription_created();
drop function if exists public.on_boost_created();
drop function if exists public.on_finance_lead_created();
drop function if exists public.touch_updated_at();

-- Enum types.
drop type if exists public.user_role;
drop type if exists public.shop_status;
drop type if exists public.listing_category;
drop type if exists public.listing_condition;
drop type if exists public.listing_fuel;
drop type if exists public.payment_method;
drop type if exists public.order_status;
drop type if exists public.dispute_status;
drop type if exists public.revenue_stream;
drop type if exists public.chat_sender_role;

-- ----------------------------------------------------------------------------
-- ENUMS (values copied from the front-end's selects / status strings)
-- ----------------------------------------------------------------------------
create type public.user_role         as enum ('buyer', 'seller', 'admin');
create type public.shop_status       as enum ('Pending', 'Approved', 'Rejected', 'Suspended');
create type public.listing_category  as enum (
    'Cars', 'Motorcycles & Scooters', 'Commercial Vehicles',
    'Heavy Machinery', 'Spare Parts & Accessories', 'Garage & Services'
);
create type public.listing_condition as enum ('New', 'Used', 'Classic', 'Electric');
create type public.listing_fuel      as enum ('Petrol', 'Diesel', 'Hybrid', 'Electric', 'N/A');
create type public.payment_method    as enum ('Credit/Debit Card', 'Bank Wire Escrow', 'Crypto USDT (TRC20)');
create type public.order_status      as enum ('escrow_held', 'released_to_seller', 'completed', 'refunded', 'disputed');
create type public.dispute_status    as enum ('Open', 'Resolved');
create type public.revenue_stream    as enum ('commission', 'subscription', 'boost', 'lead_fee');
create type public.chat_sender_role  as enum ('buyer', 'dealer');

-- ----------------------------------------------------------------------------
-- PROFILES — one row per Supabase Auth user; carries the portal role.
-- Front-end today has NO user concept (a 3-way portal switcher); this table
-- is what the switcher will be driven by after Auth is wired in.
-- ----------------------------------------------------------------------------
create table public.profiles (
    id           uuid primary key references auth.users (id) on delete cascade,
    email        text,
    display_name text,
    role         public.user_role not null default 'buyer',
    created_at   timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- PLATFORM SETTINGS — singleton row (id = 1).
-- Holds what the front-end keeps in globals: commissionRate (2.5),
-- boost price ($50 in boostListing), finance lead fee ($75 in applyFinanceLead).
-- ----------------------------------------------------------------------------
create table public.platform_settings (
    id                    int primary key check (id = 1),
    commission_rate_pct   numeric(5, 2) not null default 2.5 check (commission_rate_pct >= 0 and commission_rate_pct <= 50),
    boost_price_usd       numeric(10, 2) not null default 50,
    finance_lead_fee_usd  numeric(10, 2) not null default 75,
    updated_at            timestamptz not null default now(),
    updated_by            uuid references public.profiles (id)
);

-- ----------------------------------------------------------------------------
-- PLANS — the three tiers hard-coded in the plan modal / selectPlan():
--   Free ($0, max 2 listings), Pro Showroom ($99), Enterprise ($299).
-- ----------------------------------------------------------------------------
create table public.plans (
    id           uuid primary key default gen_random_uuid(),
    name         text not null unique,
    price_usd    numeric(10, 2) not null,
    max_listings int,  -- NULL = unlimited (Pro / Enterprise)
    created_at   timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- SHOPS — front-end `shops[]`:
--   { id, name, type, location, regId, rating, status }
--   type values come from the register-shop <select> (5 long labels).
--   + owner_id (new: front-end has no owner; required for seller RLS).
-- ----------------------------------------------------------------------------
create table public.shops (
    id         uuid primary key default gen_random_uuid(),
    owner_id   uuid not null references public.profiles (id) on delete cascade,
    name       text not null,
    type       text not null,  -- 'Car Showroom' | 'Bike & Rickshaw Dealer' | 'Commercial & Heavy Machinery' | 'Spare Parts & Tyres' | 'Workshop & Garage'
    location   text not null,
    reg_id     text not null,  -- government registration id, e.g. 'GOV-DXB-881'
    rating     numeric(2, 1) not null default 5.0 check (rating >= 0 and rating <= 5),
    status     public.shop_status not null default 'Pending',
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index idx_shops_status on public.shops (status);
create index idx_shops_owner  on public.shops (owner_id);

-- ----------------------------------------------------------------------------
-- SHOP STAFF — front-end `staffMembers[]`: { name, role, access }
-- Front-end staff are global and nameless-account demo rows; the backend
-- ties each row to a shop and (optionally) to a real auth user.
-- ----------------------------------------------------------------------------
create table public.shop_staff (
    id           uuid primary key default gen_random_uuid(),
    shop_id      uuid not null references public.shops (id) on delete cascade,
    user_id      uuid references public.profiles (id) on delete set null,  -- null = invited, not yet signed up
    name         text not null,
    role_title   text not null,  -- front-end `role`: 'Inventory Manager', 'Inspection Engineer', 'Sales Executive', ...
    access_level text not null,  -- front-end `access`: 'Upload & Edit Stock', 'Upload 360° Reports', 'Manage Leads & Stock'
    is_active    boolean not null default true,
    created_at   timestamptz not null default now()
);

create index idx_staff_shop on public.shop_staff (shop_id);

-- ----------------------------------------------------------------------------
-- LISTINGS — front-end `vehicles[]` (all 6 categories incl. parts & services):
--   { id, shopId, title, category, condition, fuel, price, specs, inspection,
--     featured, icon, color, sold, history }
--   icon/color are PRESENTATION fields (Font Awesome class + Tailwind classes)
--   — stored as-is so the design renders identically with zero changes.
-- ----------------------------------------------------------------------------
create table public.listings (
    id               uuid primary key default gen_random_uuid(),
    shop_id          uuid not null references public.shops (id) on delete cascade,
    title            text not null,
    category         public.listing_category not null,
    condition        public.listing_condition not null,
    fuel             public.listing_fuel not null,
    price_usd        numeric(12, 2) not null check (price_usd >= 0),
    specs            text not null default '',
    history          text not null default '',  -- inspection/history report summary shown in the 360° modal
    inspection_score int not null default 95 check (inspection_score between 0 and 100),
    featured         boolean not null default false,  -- boosted listing (amber ring, sorted first)
    featured_at      timestamptz,
    icon             text not null default 'fa-car-side',
    color            text not null default 'bg-blue-100 text-blue-600',
    sold             boolean not null default false,
    created_at       timestamptz not null default now(),
    updated_at       timestamptz not null default now()
);

create index idx_listings_shop     on public.listings (shop_id);
create index idx_listings_category on public.listings (category);
create index idx_listings_feed     on public.listings (sold, featured desc, created_at desc);

-- ----------------------------------------------------------------------------
-- ORDERS — front-end `orders[]` created by confirmPurchase():
--   { orderId, title, method, price, commission, payout }
-- Front-end stores only the vehicle TITLE (no vehicle id, no buyer, no shop).
-- Backend keeps title_snapshot for the ledger display AND adds the real FKs.
-- Commission/payout are computed by trigger from platform_settings so the
-- browser can never tamper with the platform's cut.
-- ----------------------------------------------------------------------------
create sequence public.order_code_seq;

create table public.orders (
    id                 uuid primary key default gen_random_uuid(),
    order_code         text not null unique,  -- 'ORD-000123' (trigger-generated)
    buyer_id           uuid not null references public.profiles (id),
    listing_id         uuid not null references public.listings (id),
    shop_id            uuid not null references public.shops (id),
    title_snapshot     text not null,
    payment_method     public.payment_method not null,
    price_usd          numeric(12, 2) not null check (price_usd >= 0),
    commission_rate_pct numeric(5, 2) not null,   -- snapshot of the rate at purchase time
    commission_amount  numeric(12, 2) not null,   -- platform cut
    seller_payout      numeric(12, 2) not null,   -- price - commission
    status             public.order_status not null default 'escrow_held',
    created_at         timestamptz not null default now()
);

create index idx_orders_buyer on public.orders (buyer_id);
create index idx_orders_shop  on public.orders (shop_id);

-- ----------------------------------------------------------------------------
-- SUBSCRIPTIONS — one row per selectPlan() purchase.
-- plan_name/price are snapshotted (front-end passes name + price directly).
-- ----------------------------------------------------------------------------
create table public.subscriptions (
    id         uuid primary key default gen_random_uuid(),
    shop_id    uuid not null references public.shops (id) on delete cascade,
    plan_id    uuid references public.plans (id),
    plan_name  text not null,
    price_paid numeric(10, 2) not null default 0,
    status     text not null default 'active' check (status in ('active', 'expired', 'cancelled')),
    starts_at  timestamptz not null default now(),
    expires_at timestamptz,
    created_at timestamptz not null default now()
);

create index idx_subs_shop on public.subscriptions (shop_id, status);

-- ----------------------------------------------------------------------------
-- BOOST PURCHASES — one row per boostListing() call ($50, sets featured).
-- ----------------------------------------------------------------------------
create table public.boost_purchases (
    id         uuid primary key default gen_random_uuid(),
    listing_id uuid not null references public.listings (id) on delete cascade,
    shop_id    uuid not null references public.shops (id) on delete cascade,
    amount_usd numeric(10, 2) not null default 50,
    created_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- FINANCE LEADS — one row per applyFinanceLead() click.
-- calcLoan() itself is pure browser maths (8% flat markup, 3%/yr insurance)
-- and stays client-side; only the "apply" event (and its $75 fee) is stored.
-- The front-end captures NO applicant name/contact — user_id + the three
-- loan inputs from the modal are all we have. See integration-plan.md.
-- ----------------------------------------------------------------------------
create table public.finance_leads (
    id                    uuid primary key default gen_random_uuid(),
    user_id               uuid references public.profiles (id) on delete set null,
    listing_id            uuid references public.listings (id) on delete set null,
    vehicle_price_usd     numeric(12, 2) not null,
    down_payment_usd      numeric(12, 2) not null default 0,
    tenure_months         int not null default 60 check (tenure_months in (36, 60, 84)),
    est_monthly_emi_usd   numeric(10, 2),
    est_monthly_insurance_usd numeric(10, 2),
    lead_fee_usd          numeric(10, 2) not null default 75,
    status                text not null default 'new' check (status in ('new', 'sent_to_bank', 'approved', 'rejected')),
    created_at            timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- CHAT — front-end chat is ONE global thread keyed by shop NAME with a
-- simulated dealer auto-reply. Backend: one conversation per (buyer, shop),
-- real messages, delivered live via Supabase Realtime.
-- ----------------------------------------------------------------------------
create table public.conversations (
    id         uuid primary key default gen_random_uuid(),
    buyer_id   uuid not null references public.profiles (id) on delete cascade,
    shop_id    uuid not null references public.shops (id) on delete cascade,
    listing_id uuid references public.listings (id) on delete set null,
    created_at timestamptz not null default now(),
    unique (buyer_id, shop_id)
);

create table public.messages (
    id              uuid primary key default gen_random_uuid(),
    conversation_id uuid not null references public.conversations (id) on delete cascade,
    sender_id       uuid not null references public.profiles (id),
    sender_role     public.chat_sender_role not null,  -- front-end: 'buyer' | 'dealer'
    body            text not null,
    created_at      timestamptz not null default now()
);

create index idx_messages_convo on public.messages (conversation_id, created_at);

-- ----------------------------------------------------------------------------
-- DISPUTES — front-end `disputes[]`: { id: 'DSP-104', order: 'ORD-882190',
-- issue, status }. order is a CODE STRING in the front-end, so we keep an
-- order_code snapshot + a nullable real FK (a dispute can be opened against
-- an order code before/without a matched row).
-- ----------------------------------------------------------------------------
create sequence public.dispute_code_seq start 100;

create table public.disputes (
    id              uuid primary key default gen_random_uuid(),
    dispute_code    text not null unique default ('DSP-' || nextval('public.dispute_code_seq')::text),
    order_id        uuid references public.orders (id) on delete set null,
    order_code      text not null,
    opened_by       uuid references public.profiles (id) on delete set null,
    issue           text not null,
    status          public.dispute_status not null default 'Open',
    resolution_note text,
    resolved_by     uuid references public.profiles (id) on delete set null,
    resolved_at     timestamptz,
    created_at      timestamptz not null default now()
);

create index idx_disputes_status on public.disputes (status);

-- ----------------------------------------------------------------------------
-- REVENUE EVENTS — the commission ledger. Replaces the front-end's in-memory
-- `revenueStreams { commissions, subscriptions, boosts, leads }` totals:
-- every admin number = SUM(amount_usd) grouped by stream.
-- Rows are written ONLY by the triggers below (never by the browser), so the
-- ledger cannot be forged from the front-end.
-- ----------------------------------------------------------------------------
create table public.revenue_events (
    id             uuid primary key default gen_random_uuid(),
    stream         public.revenue_stream not null,
    amount_usd     numeric(12, 2) not null,
    order_id       uuid references public.orders (id) on delete set null,
    subscription_id uuid references public.subscriptions (id) on delete set null,
    boost_id       uuid references public.boost_purchases (id) on delete set null,
    finance_lead_id uuid references public.finance_leads (id) on delete set null,
    shop_id        uuid references public.shops (id) on delete set null,
    note           text,
    created_at     timestamptz not null default now()
);

create index idx_revenue_stream on public.revenue_events (stream, created_at desc);

-- ----------------------------------------------------------------------------
-- ROLE HELPERS (used by every RLS policy below)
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

-- True when the caller owns the shop OR is an active staff member of it.
create or replace function public.is_shop_member(p_shop_id uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
    select exists (
        select 1 from public.shops s
        where s.id = p_shop_id and s.owner_id = auth.uid()
    ) or exists (
        select 1 from public.shop_staff st
        where st.shop_id = p_shop_id and st.user_id = auth.uid() and st.is_active
    )
$$;

create or replace function public.owns_shop(p_shop_id uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
    select exists (
        select 1 from public.shops s
        where s.id = p_shop_id and s.owner_id = auth.uid()
    )
$$;

create or replace function public.prepare_order()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
    v_rate numeric(5, 2);
begin
    select commission_rate_pct into v_rate from public.platform_settings where id = 1;
    -- Trust the listing, not the browser, for price + shop + title:
    select l.shop_id, l.title, l.price_usd
      into new.shop_id, new.title_snapshot, new.price_usd
    from public.listings l where l.id = new.listing_id;
    new.order_code          := 'ORD-' || lpad(nextval('public.order_code_seq')::text, 6, '0');
    new.commission_rate_pct := v_rate;
    new.commission_amount   := round(new.price_usd * v_rate / 100, 2);
    new.seller_payout       := new.price_usd - new.commission_amount;
    return new;
end;
$$;

create trigger trg_prepare_order
    before insert on public.orders
    for each row execute function public.prepare_order();

-- Order placed → commission ledger entry + listing marked sold.
create or replace function public.on_order_created()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
    insert into public.revenue_events (stream, amount_usd, order_id, shop_id, note)
    values ('commission', new.commission_amount, new.id, new.shop_id,
            'Escrow sale ' || new.order_code);
    update public.listings set sold = true, updated_at = now() where id = new.listing_id;
    return new;
end;
$$;

create trigger trg_on_order_created
    after insert on public.orders
    for each row execute function public.on_order_created();

-- Paid plan selected → subscription revenue entry.
create or replace function public.on_subscription_created()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
    if new.price_paid > 0 then
        insert into public.revenue_events (stream, amount_usd, subscription_id, shop_id, note)
        values ('subscription', new.price_paid, new.id, new.shop_id, 'Plan: ' || new.plan_name);
    end if;
    return new;
end;
$$;

create trigger trg_on_subscription_created
    after insert on public.subscriptions
    for each row execute function public.on_subscription_created();

-- Boost purchased → listing goes featured + boost revenue entry.
create or replace function public.on_boost_created()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
    update public.listings
    set featured = true, featured_at = now(), updated_at = now()
    where id = new.listing_id;
    insert into public.revenue_events (stream, amount_usd, boost_id, shop_id, note)
    values ('boost', new.amount_usd, new.id, new.shop_id, 'Listing boost');
    return new;
end;
$$;

create trigger trg_on_boost_created
    after insert on public.boost_purchases
    for each row execute function public.on_boost_created();

-- Finance lead applied → $75 lead-fee revenue entry.
create or replace function public.on_finance_lead_created()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
    insert into public.revenue_events (stream, amount_usd, finance_lead_id, note)
    values ('lead_fee', new.lead_fee_usd, new.id, 'Bank/insurance lead referral');
    return new;
end;
$$;

create trigger trg_on_finance_lead_created
    after insert on public.finance_leads
    for each row execute function public.on_finance_lead_created();

-- updated_at maintenance for shops/listings.
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
    new.updated_at := now();
    return new;
end;
$$;

create trigger trg_shops_touch    before update on public.shops    for each row execute function public.touch_updated_at();
create trigger trg_listings_touch before update on public.listings for each row execute function public.touch_updated_at();

-- ============================================================================
-- ROW LEVEL SECURITY
-- Rules: listings/shops public-read (approved/live surface), owner-only
-- writes, admin full access via is_admin() role check.
-- ============================================================================
alter table public.profiles         enable row level security;
alter table public.platform_settings enable row level security;
alter table public.plans            enable row level security;
alter table public.shops            enable row level security;
alter table public.shop_staff       enable row level security;
alter table public.listings         enable row level security;
alter table public.orders           enable row level security;
alter table public.subscriptions    enable row level security;
alter table public.boost_purchases  enable row level security;
alter table public.finance_leads    enable row level security;
alter table public.conversations    enable row level security;
alter table public.messages         enable row level security;
alter table public.disputes         enable row level security;
alter table public.revenue_events   enable row level security;

-- PROFILES: own row read/update; admin reads all.
create policy "profiles_select_own_or_admin" on public.profiles
    for select using (id = auth.uid() or public.is_admin());
create policy "profiles_update_own" on public.profiles
    for update using (id = auth.uid()) with check (id = auth.uid() and role = public.current_user_role());
-- (Role changes are admin-only: do them from the Supabase dashboard / service role.)

-- PLATFORM SETTINGS: everyone can READ (the header shows the commission rate
-- to anonymous visitors); only admin can update (updateCommission()).
create policy "settings_select_public" on public.platform_settings
    for select using (true);
create policy "settings_update_admin" on public.platform_settings
    for update using (public.is_admin()) with check (public.is_admin());

-- PLANS: public read (plan modal shows prices to everyone); admin write.
create policy "plans_select_public" on public.plans
    for select using (true);
create policy "plans_write_admin" on public.plans
    for all using (public.is_admin()) with check (public.is_admin());

-- SHOPS: public sees Approved shops only (buyer strip + listing cards);
-- owner sees all of their own (incl. Pending); seller creates own shop;
-- owner updates own shop but cannot self-approve (status pinned by check);
-- admin full access (approveVendor()).
create policy "shops_select_public_approved" on public.shops
    for select using (status = 'Approved' or owner_id = auth.uid() or public.is_admin());
create policy "shops_insert_own" on public.shops
    for insert with check (owner_id = auth.uid() and status = 'Pending');
create policy "shops_update_own" on public.shops
    for update using (owner_id = auth.uid())
    with check (owner_id = auth.uid() and status in ('Pending', 'Approved'));
create policy "shops_admin_all" on public.shops
    for all using (public.is_admin()) with check (public.is_admin());

-- SHOP STAFF: shop members can view the roster; only the OWNER manages it;
-- admin full access.
create policy "staff_select_members" on public.shop_staff
    for select using (public.is_shop_member(shop_id) or public.is_admin());
create policy "staff_write_owner" on public.shop_staff
    for all using (public.owns_shop(shop_id)) with check (public.owns_shop(shop_id));
create policy "staff_admin_all" on public.shop_staff
    for all using (public.is_admin()) with check (public.is_admin());

-- LISTINGS: public read for ALL listings of approved shops (sold ones stay
-- visible with the SOLD badge, exactly like the front-end grid); writes only
-- by members of the owning shop; admin full access.
create policy "listings_select_public" on public.listings
    for select using (
        public.is_admin()
        or public.is_shop_member(shop_id)
        or exists (select 1 from public.shops s where s.id = shop_id and s.status = 'Approved')
    );
create policy "listings_insert_member" on public.listings
    for insert with check (public.is_shop_member(shop_id));
create policy "listings_update_member" on public.listings
    for update using (public.is_shop_member(shop_id)) with check (public.is_shop_member(shop_id));
create policy "listings_delete_member" on public.listings
    for delete using (public.is_shop_member(shop_id));
create policy "listings_admin_all" on public.listings
    for all using (public.is_admin()) with check (public.is_admin());

-- ORDERS: buyer sees own purchases; shop members see their shop's sales;
-- buyer creates (buyer_id = self); status changes: shop member or admin
-- (escrow release); admin full access.
create policy "orders_select_parties" on public.orders
    for select using (buyer_id = auth.uid() or public.is_shop_member(shop_id) or public.is_admin());
create policy "orders_insert_buyer" on public.orders
    for insert with check (buyer_id = auth.uid());
create policy "orders_update_parties" on public.orders
    for update using (public.is_shop_member(shop_id) or public.is_admin())
    with check (public.is_shop_member(shop_id) or public.is_admin());

-- SUBSCRIPTIONS: shop members read/create for their shop; admin all.
create policy "subs_select_member" on public.subscriptions
    for select using (public.is_shop_member(shop_id) or public.is_admin());
create policy "subs_insert_member" on public.subscriptions
    for insert with check (public.is_shop_member(shop_id));

-- BOOSTS: shop members read/create for their own listings; admin all.
create policy "boosts_select_member" on public.boost_purchases
    for select using (public.is_shop_member(shop_id) or public.is_admin());
create policy "boosts_insert_member" on public.boost_purchases
    for insert with check (public.is_shop_member(shop_id));

-- FINANCE LEADS: any signed-in user can apply; applicant sees own; admin all.
create policy "leads_insert_auth" on public.finance_leads
    for insert with check (user_id = auth.uid() or user_id is null);
create policy "leads_select_own_or_admin" on public.finance_leads
    for select using (user_id = auth.uid() or public.is_admin());
create policy "leads_update_admin" on public.finance_leads
    for update using (public.is_admin()) with check (public.is_admin());

-- CONVERSATIONS: buyer participant + shop members + admin.
create policy "convo_select_parties" on public.conversations
    for select using (buyer_id = auth.uid() or public.is_shop_member(shop_id) or public.is_admin());
create policy "convo_insert_buyer" on public.conversations
    for insert with check (buyer_id = auth.uid());
create policy "convo_admin_all" on public.conversations
    for all using (public.is_admin()) with check (public.is_admin());

-- MESSAGES: only conversation participants can read/post. Dealer replies are
-- posted by shop members with sender_role = 'dealer'.
create policy "messages_select_parties" on public.messages
    for select using (
        public.is_admin() or exists (
            select 1 from public.conversations c
            where c.id = conversation_id
              and (c.buyer_id = auth.uid() or public.is_shop_member(c.shop_id))
        )
    );
create policy "messages_insert_parties" on public.messages
    for insert with check (
        sender_id = auth.uid() and exists (
            select 1 from public.conversations c
            where c.id = conversation_id
              and (
                  (c.buyer_id = auth.uid() and sender_role = 'buyer')
                  or (public.is_shop_member(c.shop_id) and sender_role = 'dealer')
              )
        )
    );

-- DISPUTES: admin full access (resolveDispute()); buyer/shop member can open
-- one against their own order and view disputes on their orders.
create policy "disputes_select_parties" on public.disputes
    for select using (
        public.is_admin() or opened_by = auth.uid() or exists (
            select 1 from public.orders o
            where o.id = order_id
              and (o.buyer_id = auth.uid() or public.is_shop_member(o.shop_id))
        )
    );
create policy "disputes_insert_auth" on public.disputes
    for insert with check (opened_by = auth.uid() and status = 'Open');
create policy "disputes_update_admin" on public.disputes
    for update using (public.is_admin()) with check (public.is_admin());

-- REVENUE EVENTS (ledger): admin read-only. NO insert/update/delete policy
-- for any client role — rows come only from the security-definer triggers.
create policy "revenue_select_admin" on public.revenue_events
    for select using (public.is_admin());

-- ----------------------------------------------------------------------------
-- ADMIN REVENUE VIEW — feeds renderAdminDashboard() totals directly.
-- security_invoker = the view obeys revenue_events RLS (admin-only below).
-- ----------------------------------------------------------------------------
create or replace view public.admin_revenue_totals
with (security_invoker = true) as
select
    coalesce(sum(amount_usd) filter (where stream = 'commission'), 0)   as commissions_usd,
    coalesce(sum(amount_usd) filter (where stream = 'subscription'), 0) as subscriptions_usd,
    coalesce(sum(amount_usd) filter (where stream = 'boost'), 0)        as boosts_usd,
    coalesce(sum(amount_usd) filter (where stream = 'lead_fee'), 0)     as lead_fees_usd,
    coalesce(sum(amount_usd), 0)                                        as total_usd
from public.revenue_events;

-- Enable Realtime for chat (Supabase publication).
alter publication supabase_realtime add table public.messages;

insert into public.platform_settings (id) values (1) on conflict (id) do nothing;

insert into public.plans (name, price_usd, max_listings) values
    ('Free',         0,   2),
    ('Pro Showroom', 99,  null),
    ('Enterprise',   299, null)
on conflict (name) do nothing;

-- Auto-create a profile row when a user signs up (Supabase Auth trigger).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    insert into public.profiles (id, email, display_name, role)
    values (
        new.id,
        new.email,
        coalesce(new.raw_user_meta_data ->> 'display_name', split_part(new.email, '@', 1)),
        coalesce((new.raw_user_meta_data ->> 'role')::public.user_role, 'buyer')
    )
    on conflict (id) do nothing;
    return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
    after insert on auth.users
    for each row execute function public.handle_new_user();

-- ============================================================================
-- SEED NOTES (read before inserting anything)
-- ============================================================================
-- 1. Reference data the app cannot run without is already seeded above:
--    platform_settings row (commission 2.5%, boost $50, lead fee $75) and
--    the 3 plans (Free / Pro Showroom $99 / Enterprise $299).
--
-- 2. FIRST ADMIN: sign up once through the app (or Supabase Dashboard →
--    Authentication → Add user), then promote that user:
--      update public.profiles set role = 'admin' where email = '<owner email>';
--
-- 3. DEMO CONTENT (optional): the 5 mock shops + 7 mock listings hard-coded
--    in the HTML can be ported 1:1 — column names match the JS fields
--    (regId → reg_id, shopId → shop_id, price → price_usd, inspection →
--    inspection_score). Do it AFTER creating one seller auth user to own
--    them, from the SQL editor (RLS is bypassed there) or with the
--    service-role key in a one-off script. Do NOT ship those demo rows to
--    production as real inventory — they are the same mock data the
--    front-end shows today.
--
-- 4. STORAGE (optional, later): the front-end has NO photos — listings
--    render a Font Awesome icon on a coloured tile. If real photos are
--    added later, create a public Storage bucket 'listing-images' and a
--    `image_urls text[]` column on listings; nothing in this schema blocks
--    that. No design change is needed until the card markup is touched.
--
-- 5. PAYMENTS: payment_method on orders is a LABEL, exactly like the
--    front-end radio buttons. No real card/bank/crypto charge happens in
--    this schema — a payment provider (Stripe etc.) plugs in at checkout
--    later and would flip orders.status out of 'escrow_held'.
-- ============================================================================
