-- DropCart core schema.
-- Rules this file enforces: money is whole kobo (bigint); the database, not the browser, owns prices,
-- stock, identity and status; every ledger is append-only.

create schema if not exists private;                       -- helper code that must never be callable from the app
revoke all on schema private from public;
grant usage on schema private to anon, authenticated, service_role;

do $$ begin
  if not exists (select 1 from pg_type t join pg_namespace n on n.oid = t.typnamespace where n.nspname = 'public' and t.typname = 'app_role') then
    create type public.app_role as enum ('admin', 'seller', 'deliverer', 'user');
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 0. Remove the unused auth scaffold (0 rows live). Replaced below.
-- ---------------------------------------------------------------------------------------------
drop policy if exists "Admins can view all receipts" on storage.objects;
drop policy if exists "Users can upload receipts" on storage.objects;
drop policy if exists "Users can view own receipts" on storage.objects;
drop policy if exists "Sellers can upload product images" on storage.objects;
drop policy if exists "Public can view product images" on storage.objects;
drop trigger if exists on_auth_user_created on auth.users;
drop table if exists public.profiles cascade;
drop table if exists public.user_roles cascade;
drop function if exists public.handle_new_user();
drop function if exists public.has_role(uuid, public.app_role);
drop function if exists public.update_updated_at_column();

-- ---------------------------------------------------------------------------------------------
-- 1. Reference data (admin-managed)
-- ---------------------------------------------------------------------------------------------
create table public.app_config (
  key        text primary key,
  value      bigint not null,
  note       text,
  updated_at timestamptz not null default now()
);

create table public.categories (
  id         uuid primary key default gen_random_uuid(),
  slug       text not null unique,
  name       text not null,
  sort_order int  not null default 0,
  is_active  boolean not null default true,
  commission_bps int check (commission_bps between 0 and 10000)   -- DropCart's cut for this category; null = use the default
);

-- Where DropCart operates: country -> state/region -> institution. Everything can be LISTED (so students
-- can pick their school and we can see demand); only institutions marked 'live' can take orders.
create table public.countries (
  code      text primary key check (code ~ '^[A-Z]{2}$'),
  name      text not null,
  currency  text not null check (currency ~ '^[A-Z]{3}$'),
  is_active boolean not null default false           -- true once payments work in that country
);

create table public.regions (
  id           uuid primary key default gen_random_uuid(),
  country_code text not null references public.countries (code),
  name         text not null,
  unique (country_code, name)
);

create table public.institutions (
  id         uuid primary key default gen_random_uuid(),
  region_id  uuid not null references public.regions (id),
  name       text not null check (char_length(name) between 2 and 200),
  short_name text,
  kind       text not null default 'university' check (kind in ('university', 'polytechnic', 'college_of_education', 'college', 'school', 'other')),
  slug       text not null unique,
  status     text not null default 'listed' check (status in ('listed', 'live')),
  created_at timestamptz not null default now(),
  unique (region_id, name)
);
create index institutions_region on public.institutions (region_id);
create index institutions_name on public.institutions (lower(name));

-- Hostels / halls / residences / pick-up points inside an institution.
create table public.halls (
  id               uuid primary key default gen_random_uuid(),
  institution_id   uuid not null references public.institutions (id),
  code             text not null,
  name             text not null,
  zone             text not null default 'campus',
  delivery_enabled boolean not null default true,
  sort_order       int not null default 0,
  unique (institution_id, code)
);

-- Highest min_subtotal_kobo that is <= (subtotal - discount) wins, within the hall's zone.
-- institution_id null = the default steps used by every institution that has no steps of its own.
create table public.delivery_fee_rules (
  id                uuid primary key default gen_random_uuid(),
  institution_id    uuid references public.institutions (id),
  zone              text not null,
  min_subtotal_kobo bigint not null check (min_subtotal_kobo >= 0),
  fee_kobo          bigint not null check (fee_kobo >= 0),
  is_active         boolean not null default true
);
create unique index delivery_fee_rules_step on public.delivery_fee_rules
  (coalesce(institution_id, '00000000-0000-0000-0000-000000000000'::uuid), zone, min_subtotal_kobo);

create table public.seller_tiers (
  code             text primary key,
  name             text not null,
  max_products     int check (max_products > 0),           -- null = unlimited
  monthly_fee_kobo bigint not null default 0 check (monthly_fee_kobo >= 0),
  sort_order       int not null default 0
);

-- ---------------------------------------------------------------------------------------------
-- 2. People
-- ---------------------------------------------------------------------------------------------
create table public.profiles (
  id               uuid primary key references auth.users (id) on delete cascade,
  full_name        text not null default '' check (char_length(full_name) <= 120),
  email            text not null default '',
  phone            text not null default '' check (char_length(phone) <= 20),
  institution_id   uuid references public.institutions (id),
  hall_id          uuid references public.halls (id),
  marketing_opt_in boolean not null default false,
  referral_code    text not null unique,
  referred_by      uuid references public.profiles (id),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create table public.user_roles (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  role       public.app_role not null,
  created_at timestamptz not null default now(),
  unique (user_id, role)
);

-- Storefront profile: what shoppers may see.
create table public.sellers (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid unique references public.profiles (id),   -- null for DropCart's own house seller
  business_name text not null check (char_length(business_name) between 2 and 80),
  description   text not null default '' check (char_length(description) <= 1000),
  logo_url      text,
  is_house      boolean not null default false,
  created_at    timestamptz not null default now()
);
create unique index sellers_one_house on public.sellers (is_house) where is_house;

-- Account side: status, plan, commission, payout details. Visible only to the owner and admins.
create table public.seller_accounts (
  seller_id      uuid primary key references public.sellers (id) on delete cascade,
  status         text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'suspended')),
  tier           text not null default 'free' references public.seller_tiers (code),
  commission_bps int check (commission_bps between 0 and 10000),   -- null = use app_config default
  approved_at    timestamptz,
  phone          text not null default '' check (char_length(phone) <= 20),
  bank_name      text not null default '' check (char_length(bank_name) <= 80),
  account_number text not null default '' check (char_length(account_number) <= 20),
  account_name   text not null default '' check (char_length(account_name) <= 120),
  updated_at     timestamptz not null default now()
);

-- Which institutions a seller delivers to. A shopper can only buy from sellers that serve their institution.
create table public.seller_institutions (
  seller_id      uuid not null references public.sellers (id) on delete cascade,
  institution_id uuid not null references public.institutions (id),
  primary key (seller_id, institution_id)
);
create index seller_institutions_inst on public.seller_institutions (institution_id);

-- ---------------------------------------------------------------------------------------------
-- 3. Catalogue
-- ---------------------------------------------------------------------------------------------
create table public.products (
  id              uuid primary key default gen_random_uuid(),
  seller_id       uuid not null references public.sellers (id),
  category_id     uuid references public.categories (id),
  name            text not null check (char_length(name) between 2 and 160),
  description     text not null default '' check (char_length(description) <= 4000),
  price_kobo      bigint not null check (price_kobo > 0),
  compare_at_kobo bigint check (compare_at_kobo is null or compare_at_kobo > price_kobo),
  stock           int not null default 0 check (stock >= 0),
  status          text not null default 'draft' check (status in ('draft', 'active', 'archived')),
  legacy_id       text unique,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index products_listing on public.products (status, category_id);
create index products_seller on public.products (seller_id);

create table public.product_images (
  id         uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products (id) on delete cascade,
  url        text not null check (char_length(url) between 8 and 600),
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);
create index product_images_product on public.product_images (product_id, sort_order);

-- Every change to stock leaves a row here; stock = sum(delta) always.
create table public.stock_movements (
  id         bigint generated always as identity primary key,
  product_id uuid not null references public.products (id),
  delta      int not null check (delta <> 0),
  reason     text not null check (reason in ('initial', 'order', 'order_cancel', 'seller_adjust', 'admin_adjust')),
  order_id   uuid,
  actor_id   uuid,
  note       text,
  created_at timestamptz not null default now()
);
create index stock_movements_product on public.stock_movements (product_id);

-- ---------------------------------------------------------------------------------------------
-- 4. Promotions
-- ---------------------------------------------------------------------------------------------
create table public.promo_codes (
  id                uuid primary key default gen_random_uuid(),
  code              text not null check (code = upper(code) and char_length(code) between 4 and 40),
  kind              text not null check (kind in ('percent', 'fixed')),
  value             bigint not null check (value > 0 and (kind <> 'percent' or value <= 100)),  -- percent, or kobo
  max_discount_kobo bigint check (max_discount_kobo > 0),
  min_subtotal_kobo bigint not null default 0 check (min_subtotal_kobo >= 0),
  starts_at         timestamptz,
  expires_at        timestamptz,
  max_uses          int check (max_uses > 0),
  used_count        int not null default 0 check (used_count >= 0),
  per_user_limit    int not null default 1 check (per_user_limit > 0),
  is_active         boolean not null default true,
  created_at        timestamptz not null default now()
);
create unique index promo_codes_code on public.promo_codes (code);

-- ---------------------------------------------------------------------------------------------
-- 5. Orders and money
-- ---------------------------------------------------------------------------------------------
create table public.orders (
  id                uuid primary key default gen_random_uuid(),
  order_no          text not null unique,
  user_id           uuid not null references public.profiles (id),
  idempotency_key   text not null check (char_length(idempotency_key) between 8 and 100),
  payment_status    text not null default 'unpaid' check (payment_status in ('unpaid', 'paid', 'refund_due', 'refunded')),
  fulfilment_status text not null default 'placed' check (fulfilment_status in ('placed', 'confirmed', 'preparing', 'out_for_delivery', 'delivered', 'cancelled')),
  payment_reference text not null unique check (payment_reference ~ '^DCO-[0-9A-F]{20}$'),
  subtotal_kobo     bigint not null check (subtotal_kobo > 0),
  discount_kobo     bigint not null default 0 check (discount_kobo >= 0),
  delivery_fee_kobo bigint not null default 0 check (delivery_fee_kobo >= 0),
  wallet_applied_kobo bigint not null default 0 check (wallet_applied_kobo >= 0),
  amount_due_kobo   bigint not null check (amount_due_kobo >= 0),  -- what the card provider must collect
  promo_id          uuid references public.promo_codes (id),
  currency          text not null default 'NGN',
  institution_id    uuid not null references public.institutions (id),
  hall_id           uuid not null references public.halls (id),
  delivery_zone     text not null,
  delivery_address  text not null,
  contact_name      text not null,
  contact_phone     text not null,
  note              text,
  rider_id          uuid references public.profiles (id),
  expires_at        timestamptz,
  paid_at           timestamptz,
  delivered_at      timestamptz,
  cancelled_at      timestamptz,
  cancel_reason     text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  unique (user_id, idempotency_key),
  constraint orders_money_adds_up check (
    discount_kobo <= subtotal_kobo
    and amount_due_kobo = subtotal_kobo - discount_kobo + delivery_fee_kobo - wallet_applied_kobo)
);
create index orders_user on public.orders (user_id, created_at desc);
create index orders_rider on public.orders (rider_id) where rider_id is not null;
create index orders_expiry on public.orders (expires_at) where payment_status = 'unpaid' and fulfilment_status = 'placed';

create table public.order_items (
  id                 uuid primary key default gen_random_uuid(),
  order_id           uuid not null references public.orders (id),
  product_id         uuid not null references public.products (id),
  seller_id          uuid not null references public.sellers (id),
  product_name       text not null,                              -- snapshot
  unit_price_kobo    bigint not null check (unit_price_kobo > 0),-- snapshot
  quantity           int not null check (quantity between 1 and 99),
  line_total_kobo    bigint generated always as (unit_price_kobo * quantity) stored,
  commission_bps     int not null check (commission_bps between 0 and 10000),
  commission_kobo    bigint not null check (commission_kobo >= 0),
  processing_fee_kobo bigint not null default 0 check (processing_fee_kobo >= 0),   -- payment-gateway cost passed to the seller
  seller_payable_kobo bigint not null check (seller_payable_kobo >= 0),
  unique (order_id, product_id),
  check (commission_kobo + processing_fee_kobo + seller_payable_kobo = unit_price_kobo * quantity)
);
create index order_items_order  on public.order_items (order_id);
create index order_items_seller on public.order_items (seller_id);
create index order_items_product on public.order_items (product_id);

create table public.promo_redemptions (
  id           uuid primary key default gen_random_uuid(),
  promo_id     uuid not null references public.promo_codes (id),
  user_id      uuid not null references public.profiles (id),
  order_id     uuid not null unique references public.orders (id),
  discount_kobo bigint not null check (discount_kobo > 0),
  created_at   timestamptz not null default now(),
  released_at  timestamptz                                       -- set when the order is cancelled
);
create index promo_redemptions_lookup on public.promo_redemptions (promo_id, user_id) where released_at is null;

-- Money received from Flutterwave / Korapay. One row per provider transaction.
create table public.payments (
  id             uuid primary key default gen_random_uuid(),
  order_id       uuid not null references public.orders (id),
  provider       text not null check (provider in ('flutterwave', 'korapay')),
  provider_tx_id text not null,
  reference      text not null,
  amount_kobo    bigint not null check (amount_kobo >= 0),
  currency       text not null default 'NGN',
  status         text not null check (status in ('success', 'failed', 'refund_due', 'refunded')),
  note           text,
  raw            jsonb not null default '{}'::jsonb,
  created_at     timestamptz not null default now(),
  resolved_at    timestamptz,
  unique (provider, provider_tx_id)
);
create index payments_order on public.payments (order_id);
create index payments_open_refunds on public.payments (created_at) where status = 'refund_due';

create table public.order_events (
  id         bigint generated always as identity primary key,
  order_id   uuid not null references public.orders (id),
  actor_id   uuid,
  kind       text not null,
  detail     jsonb not null default '{}'::jsonb,   -- never put secrets or provider payloads here
  created_at timestamptz not null default now()
);
create index order_events_order on public.order_events (order_id, id);

create table public.wallet_ledger (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references public.profiles (id),
  amount_kobo bigint not null check (amount_kobo <> 0),             -- + credit, - debit
  reason      text not null check (reason in ('referral_reward', 'referral_welcome', 'order_spend', 'order_refund', 'overpayment', 'refund_credit', 'admin_adjust')),
  ref_id      uuid,
  note        text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);
create index wallet_ledger_user on public.wallet_ledger (user_id);
create unique index wallet_ledger_once on public.wallet_ledger (user_id, reason, ref_id) where ref_id is not null;

create table public.referrals (
  id          uuid primary key default gen_random_uuid(),
  referrer_id uuid not null references public.profiles (id),
  referred_id uuid not null unique references public.profiles (id),
  status      text not null default 'pending' check (status in ('pending', 'rewarded')),
  reward_kobo bigint not null default 0,
  created_at  timestamptz not null default now(),
  rewarded_at timestamptz,
  check (referrer_id <> referred_id)
);

create table public.reviews (
  id            uuid primary key default gen_random_uuid(),
  product_id    uuid not null references public.products (id),
  order_item_id uuid not null unique references public.order_items (id),
  user_id       uuid not null references public.profiles (id),
  reviewer_name text not null default '',
  rating        int not null check (rating between 1 and 5),
  comment       text not null default '' check (char_length(comment) <= 1000),
  created_at    timestamptz not null default now()
);
create index reviews_product on public.reviews (product_id, created_at desc);

create table public.payouts (
  id          uuid primary key default gen_random_uuid(),
  seller_id   uuid not null references public.sellers (id),
  amount_kobo bigint not null check (amount_kobo > 0),
  reference   text not null default '',
  note        text,
  paid_by     uuid not null,
  paid_at     timestamptz not null default now()
);
create index payouts_seller on public.payouts (seller_id);

create table public.audit_log (
  id          bigint generated always as identity primary key,
  actor_id    uuid,
  action      text not null,
  target_type text,
  target_id   text,
  detail      jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------------------------------
-- 6. Helper code (schema private: not reachable through the public API)
-- ---------------------------------------------------------------------------------------------
create function private.touch_updated_at() returns trigger language plpgsql set search_path = '' as
$$ begin new.updated_at := now(); return new; end $$;

create function private.deny_mutation() returns trigger language plpgsql set search_path = '' as
$$ begin raise exception 'append_only: % on % is not allowed', tg_op, tg_table_name using errcode = '42501'; end $$;

create function private.gen_code(n int) returns text language plpgsql volatile set search_path = '' as
$$
declare a constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; s text := ''; i int;
begin
  for i in 1..n loop s := s || substr(a, 1 + floor(random() * 32)::int, 1); end loop;
  return s;
end $$;

create function private.config_int(p_key text, p_default bigint) returns bigint
language sql stable security definer set search_path = '' as
$$ select coalesce((select value from public.app_config where key = p_key), p_default) $$;

create function private.has_role(p_user uuid, p_role public.app_role) returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.user_roles where user_id = p_user and role = p_role) $$;

create function private.is_admin() returns boolean
language sql stable security definer set search_path = '' as
$$ select coalesce(private.has_role(auth.uid(), 'admin'), false) $$;

create function private.my_seller_id() returns uuid
language sql stable security definer set search_path = '' as
$$ select id from public.sellers where user_id = auth.uid() $$;

create function private.seller_is_live(p_seller uuid) returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.seller_accounts a where a.seller_id = p_seller and a.status = 'approved') $$;

-- Order of precedence: this seller's own deal, then the product category's rate, then the platform default.
-- DropCart's own (house) products keep 100%.
create function private.seller_commission_bps(p_seller uuid, p_category uuid) returns int
language sql stable security definer set search_path = '' as
$$
  select case when s.is_house then 10000
              else coalesce(a.commission_bps,
                            (select c.commission_bps from public.categories c where c.id = p_category),
                            private.config_int('default_commission_bps', 0)::int) end
  from public.sellers s join public.seller_accounts a on a.seller_id = s.id
  where s.id = p_seller
$$;

create function private.audit(p_action text, p_target_type text, p_target_id text, p_detail jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = '' as
$$ insert into public.audit_log (actor_id, action, target_type, target_id, detail) values (auth.uid(), p_action, p_target_type, p_target_id, coalesce(p_detail, '{}'::jsonb)) $$;

create function private.log_event(p_order uuid, p_actor uuid, p_kind text, p_detail jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = '' as
$$ insert into public.order_events (order_id, actor_id, kind, detail) values (p_order, p_actor, p_kind, coalesce(p_detail, '{}'::jsonb)) $$;

create function private.can_review(p_order_item uuid, p_product uuid) returns boolean
language sql stable security definer set search_path = '' as
$$
  select exists (
    select 1 from public.order_items oi join public.orders o on o.id = oi.order_id
    where oi.id = p_order_item and oi.product_id = p_product
      and o.user_id = auth.uid() and o.fulfilment_status = 'delivered')
$$;

-- Wallet can never go below zero, whoever writes to it.
create function private.wallet_guard() returns trigger language plpgsql security definer set search_path = '' as
$$
declare v_balance bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended('wallet:' || new.user_id::text, 0));
  select coalesce(sum(amount_kobo), 0) into v_balance from public.wallet_ledger where user_id = new.user_id;
  if v_balance + new.amount_kobo < 0 then raise exception 'insufficient_wallet_balance'; end if;
  return new;
end $$;

-- Orders: money columns are frozen; statuses can only move forward.
create function private.guard_orders() returns trigger language plpgsql set search_path = '' as
$$
begin
  if (new.subtotal_kobo, new.discount_kobo, new.delivery_fee_kobo, new.wallet_applied_kobo, new.amount_due_kobo, new.user_id, new.payment_reference, new.order_no, new.currency, new.institution_id)
     is distinct from
     (old.subtotal_kobo, old.discount_kobo, old.delivery_fee_kobo, old.wallet_applied_kobo, old.amount_due_kobo, old.user_id, old.payment_reference, old.order_no, old.currency, old.institution_id) then
    raise exception 'order_money_is_frozen';
  end if;
  if old.fulfilment_status in ('delivered', 'cancelled') and new.fulfilment_status <> old.fulfilment_status then
    raise exception 'order_is_final';
  end if;
  if old.payment_status <> 'unpaid' and new.payment_status = 'unpaid' then
    raise exception 'payment_cannot_go_back';
  end if;
  if old.payment_status = 'refunded' and new.payment_status <> 'refunded' then
    raise exception 'payment_cannot_go_back';
  end if;
  return new;
end $$;

-- Payments: only the refund bookkeeping may change.
create function private.guard_payments() returns trigger language plpgsql set search_path = '' as
$$
begin
  if tg_op = 'DELETE' then raise exception 'append_only: DELETE on payments is not allowed' using errcode = '42501'; end if;
  if (new.order_id, new.provider, new.provider_tx_id, new.reference, new.amount_kobo, new.currency, new.created_at)
     is distinct from
     (old.order_id, old.provider, old.provider_tx_id, old.reference, old.amount_kobo, old.currency, old.created_at)
     or not (old.status = new.status or (old.status = 'refund_due' and new.status = 'refunded')) then
    raise exception 'payment_is_frozen';
  end if;
  return new;
end $$;

-- Sellers can only list as many products as their plan allows (DropCart's house seller is exempt).
create function private.guard_product_limit() returns trigger language plpgsql security definer set search_path = '' as
$$
declare v_max int; v_count int;
begin
  if new.status = 'archived' then return new; end if;
  if tg_op = 'UPDATE' and old.status <> 'archived' then return new; end if;
  select t.max_products into v_max
  from public.sellers s join public.seller_accounts a on a.seller_id = s.id join public.seller_tiers t on t.code = a.tier
  where s.id = new.seller_id and not s.is_house;
  if v_max is null then return new; end if;
  select count(*) into v_count from public.products where seller_id = new.seller_id and status <> 'archived' and id <> new.id;
  if v_count + 1 > v_max then raise exception 'product_limit_reached'; end if;
  return new;
end $$;

create function private.log_initial_stock() returns trigger language plpgsql security definer set search_path = '' as
$$
begin
  if new.stock > 0 then
    insert into public.stock_movements (product_id, delta, reason, actor_id) values (new.id, new.stock, 'initial', auth.uid());
  end if;
  return new;
end $$;

create function private.set_reviewer_name() returns trigger language plpgsql security definer set search_path = '' as
$$
begin
  select coalesce(nullif(split_part(btrim(full_name), ' ', 1), ''), 'Student') into new.reviewer_name from public.profiles where id = new.user_id;
  return new;
end $$;

-- A new sign-up becomes an ordinary shopper. It never reads a role from the sign-up form data.
create function private.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as
$$
declare v_code text;
begin
  loop
    v_code := private.gen_code(8);
    exit when not exists (select 1 from public.profiles where referral_code = v_code);
  end loop;
  insert into public.profiles (id, full_name, email, referral_code)
  values (new.id,
          left(coalesce(nullif(btrim(new.raw_user_meta_data ->> 'full_name'), ''), nullif(btrim(new.raw_user_meta_data ->> 'name'), ''), ''), 120),
          coalesce(new.email, ''), v_code);
  insert into public.user_roles (user_id, role) values (new.id, 'user');
  return new;
end $$;

-- Every change to a commission rate or a platform setting is written to the audit log.
create function private.audit_rate_change() returns trigger language plpgsql security definer set search_path = '' as
$$
begin
  if tg_table_name = 'app_config' then
    if new.value is distinct from old.value then
      perform private.audit('config_changed', 'app_config', new.key, jsonb_build_object('from', old.value, 'to', new.value));
    end if;
  elsif tg_table_name = 'categories' then
    if new.commission_bps is distinct from old.commission_bps then
      perform private.audit('category_commission', 'category', new.id::text, jsonb_build_object('name', new.name, 'from', old.commission_bps, 'to', new.commission_bps));
    end if;
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 7. Triggers
-- ---------------------------------------------------------------------------------------------
create trigger t_touch before update on public.profiles        for each row execute function private.touch_updated_at();
create trigger t_touch before update on public.products        for each row execute function private.touch_updated_at();
create trigger t_touch before update on public.orders          for each row execute function private.touch_updated_at();
create trigger t_touch before update on public.seller_accounts for each row execute function private.touch_updated_at();
create trigger t_touch before update on public.app_config      for each row execute function private.touch_updated_at();

create trigger t_append_only before update or delete on public.wallet_ledger    for each row execute function private.deny_mutation();
create trigger t_append_only before update or delete on public.order_events     for each row execute function private.deny_mutation();
create trigger t_append_only before update or delete on public.stock_movements  for each row execute function private.deny_mutation();
create trigger t_append_only before update or delete on public.audit_log        for each row execute function private.deny_mutation();
create trigger t_append_only before update or delete on public.order_items      for each row execute function private.deny_mutation();
create trigger t_append_only before update or delete on public.payouts          for each row execute function private.deny_mutation();

create trigger t_audit_rates after update on public.app_config for each row execute function private.audit_rate_change();
create trigger t_audit_rates after update of commission_bps on public.categories for each row execute function private.audit_rate_change();

create trigger t_wallet_guard   before insert on public.wallet_ledger for each row execute function private.wallet_guard();
create trigger t_guard_orders   before update on public.orders        for each row execute function private.guard_orders();
create trigger t_guard_payments before update or delete on public.payments for each row execute function private.guard_payments();
create trigger t_product_limit  before insert or update of status on public.products for each row execute function private.guard_product_limit();
create trigger t_initial_stock  after insert on public.products       for each row execute function private.log_initial_stock();
create trigger t_reviewer_name  before insert on public.reviews       for each row execute function private.set_reviewer_name();

create trigger on_auth_user_created after insert on auth.users for each row execute function private.handle_new_user();
