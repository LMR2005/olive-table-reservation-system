-- Olive Table reservation system - Supabase database setup
-- Run this in the Supabase SQL Editor (Dashboard -> SQL Editor -> New query).
-- It creates the tables, seed data, and RPC functions used by the app.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  email text not null,
  phone text not null,
  created_at timestamptz not null default now()
);

create index if not exists customers_email_idx on public.customers (lower(email));

create table if not exists public.restaurant_settings (
  id integer primary key check (id = 1),
  deposit_per_table_lkr integer not null default 2000 check (deposit_per_table_lkr >= 0),
  updated_at timestamptz not null default now()
);

insert into public.restaurant_settings (id, deposit_per_table_lkr)
values (1, 2000)
on conflict (id) do nothing;

create table if not exists public.restaurant_tables (
  id bigint generated always as identity primary key,
  table_number integer not null unique,
  capacity integer not null check (capacity > 0),
  booking_channel text not null default 'online',
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.table_combinations (
  id bigint generated always as identity primary key,
  table_1_id bigint not null references public.restaurant_tables(id) on delete cascade,
  table_2_id bigint not null references public.restaurant_tables(id) on delete cascade,
  is_active boolean not null default true,
  constraint table_combinations_distinct check (table_1_id <> table_2_id),
  constraint table_combinations_unique unique (table_1_id, table_2_id)
);

create table if not exists public.reservations (
  id uuid primary key default gen_random_uuid(),
  booking_reference text not null unique,
  customer_id uuid not null references public.customers(id) on delete restrict,
  party_size integer not null check (party_size > 0),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  status text not null default 'pending_payment'
    check (status in ('pending_payment', 'confirmed', 'checked_in', 'completed', 'cancelled', 'no_show', 'expired')),
  deposit_amount_lkr integer not null default 0 check (deposit_amount_lkr >= 0),
  special_requests text,
  is_joined boolean not null default false,
  payment_deadline timestamptz,
  payment_token_hash text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint reservations_time_range check (ends_at > starts_at)
);

create index if not exists reservations_starts_at_idx on public.reservations (starts_at desc);
create index if not exists reservations_status_idx on public.reservations (status);

create table if not exists public.reservation_tables (
  id bigint generated always as identity primary key,
  reservation_id uuid not null references public.reservations(id) on delete cascade,
  table_id bigint not null references public.restaurant_tables(id) on delete restrict,
  assignment_status text not null default 'confirmed'
    check (assignment_status in ('confirmed', 'released')),
  created_at timestamptz not null default now(),
  unique (reservation_id, table_id)
);

create index if not exists reservation_tables_table_idx on public.reservation_tables (table_id);
create index if not exists reservation_tables_reservation_idx on public.reservation_tables (reservation_id);

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  reservation_id uuid not null references public.reservations(id) on delete cascade,
  provider text not null,
  provider_order_id text not null unique,
  provider_payment_id text,
  amount_lkr integer not null check (amount_lkr >= 0),
  currency text not null default 'LKR',
  status text not null default 'pending'
    check (status in ('pending', 'verified', 'failed', 'cancelled', 'refunded')),
  payment_method text,
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists payments_reservation_idx on public.payments (reservation_id);

-- Only one pending PayHere attempt per reservation (matches app logic).
create unique index if not exists payments_one_pending_payhere
  on public.payments (reservation_id)
  where provider = 'payhere' and status = 'pending';

-- updated_at helper
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists trg_reservations_updated_at on public.reservations;
create trigger trg_reservations_updated_at
before update on public.reservations
for each row execute function public.set_updated_at();

drop trigger if exists trg_payments_updated_at on public.payments;
create trigger trg_payments_updated_at
before update on public.payments
for each row execute function public.set_updated_at();

drop trigger if exists trg_settings_updated_at on public.restaurant_settings;
create trigger trg_settings_updated_at
before update on public.restaurant_settings
for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- RPC: get_booked_tables
-- Returns table_id rows for tables that conflict with the requested window.
-- ---------------------------------------------------------------------------

create or replace function public.get_booked_tables(
  p_starts_at timestamptz,
  p_ends_at timestamptz
)
returns table (table_id bigint)
language sql
stable
as $$
  select distinct rt.table_id
  from public.reservation_tables rt
  join public.reservations r on r.id = rt.reservation_id
  where rt.assignment_status = 'confirmed'
    and r.status in ('pending_payment', 'confirmed', 'checked_in')
    and r.starts_at < p_ends_at
    and r.ends_at > p_starts_at;
$$;

-- ---------------------------------------------------------------------------
-- RPC: create_reservation
-- Creates/looks up a customer, creates a pending reservation, assigns tables,
-- and returns the public booking details (including a one-time payment token).
-- ---------------------------------------------------------------------------

create or replace function public.create_reservation(
  p_name text,
  p_email text,
  p_phone text,
  p_guests integer,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_table_ids bigint[],
  p_notes text default null,
  p_is_joined boolean default false
)
returns jsonb
language plpgsql
security definer
as $$
declare
  v_customer_id uuid;
  v_reservation_id uuid;
  v_booking_reference text;
  v_payment_token text;
  v_payment_token_hash text;
  v_deposit_per_table integer;
  v_deposit_amount integer;
  v_table_id bigint;
  v_table_capacity integer;
  v_conflict boolean;
begin
  if p_table_ids is null or array_length(p_table_ids, 1) is null then
    raise exception 'At least one table is required';
  end if;

  -- Lock selected table rows to prevent race conditions.
  foreach v_table_id in array p_table_ids loop
    perform id from public.restaurant_tables where id = v_table_id and is_active = true for update;
    if not found then
      raise exception 'Selected table is not available';
    end if;
  end loop;

  -- Conflict check (active reservations overlapping the requested window).
  select exists (
    select 1
    from public.reservation_tables rt
    join public.reservations r on r.id = rt.reservation_id
    where rt.table_id = any(p_table_ids)
      and rt.assignment_status = 'confirmed'
      and r.status in ('pending_payment', 'confirmed', 'checked_in')
      and r.starts_at < p_ends_at
      and r.ends_at > p_starts_at
  ) into v_conflict;

  if v_conflict then
    -- Use exclusion-violation-style code so the API can map it to 409.
    raise exception using errcode = '23P01', message = 'One or more selected tables are no longer available';
  end if;

  -- Upsert-ish customer by email (simple approach).
  select id into v_customer_id
  from public.customers
  where lower(email) = lower(trim(p_email))
  limit 1;

  if v_customer_id is null then
    insert into public.customers (full_name, email, phone)
    values (trim(p_name), trim(p_email), trim(p_phone))
    returning id into v_customer_id;
  else
    update public.customers
    set full_name = trim(p_name), phone = trim(p_phone)
    where id = v_customer_id;
  end if;

  select deposit_per_table_lkr into v_deposit_per_table
  from public.restaurant_settings
  where id = 1;

  v_deposit_per_table := coalesce(v_deposit_per_table, 2000);

  -- Deposit matches the front-end rule: 2-seat tables count as half.
  select coalesce(sum(case when capacity <= 2 then v_deposit_per_table / 2 else v_deposit_per_table end), 0)::integer
  into v_deposit_amount
  from public.restaurant_tables
  where id = any(p_table_ids);

  v_booking_reference := 'OLT-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  v_payment_token := encode(gen_random_bytes(32), 'hex');
  v_payment_token_hash := encode(digest(v_payment_token, 'sha256'), 'hex');

  insert into public.reservations (
    booking_reference,
    customer_id,
    party_size,
    starts_at,
    ends_at,
    status,
    deposit_amount_lkr,
    special_requests,
    is_joined,
    payment_deadline,
    payment_token_hash
  ) values (
    v_booking_reference,
    v_customer_id,
    p_guests,
    p_starts_at,
    p_ends_at,
    'pending_payment',
    v_deposit_amount,
    nullif(trim(p_notes), ''),
    coalesce(p_is_joined, false),
    now() + interval '30 minutes',
    v_payment_token_hash
  )
  returning id into v_reservation_id;

  foreach v_table_id in array p_table_ids loop
    insert into public.reservation_tables (reservation_id, table_id, assignment_status)
    values (v_reservation_id, v_table_id, 'confirmed');
  end loop;

  return jsonb_build_object(
    'reservation_id', v_reservation_id,
    'booking_reference', v_booking_reference,
    'payment_token', v_payment_token,
    'deposit_amount_lkr', v_deposit_amount
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- RPC: process_payhere_notification
-- Idempotently records a PayHere status update and confirms/cancels reservation.
-- ---------------------------------------------------------------------------

create or replace function public.process_payhere_notification(
  p_order_id text,
  p_payment_id text,
  p_amount_lkr integer,
  p_currency text,
  p_status_code text,
  p_payment_method text default null
)
returns jsonb
language plpgsql
security definer
as $$
declare
  v_payment public.payments%rowtype;
  v_new_status text;
  v_result text;
begin
  select * into v_payment
  from public.payments
  where provider = 'payhere' and provider_order_id = p_order_id
  for update;

  if not found then
    raise exception 'Payment not found';
  end if;

  -- Idempotent: if already verified, return success.
  if v_payment.status = 'verified' then
    return jsonb_build_object('result', 'already_verified');
  end if;

  if p_status_code = '2' then
    v_new_status := 'verified';
    v_result := 'verified';
  elsif p_status_code = '0' then
    v_new_status := 'pending';
    v_result := 'pending';
  elsif p_status_code in ('-1', '-2', '-3') then
    v_new_status := 'cancelled';
    v_result := 'cancelled';
  else
    v_new_status := 'failed';
    v_result := 'failed';
  end if;

  update public.payments
  set status = v_new_status,
      provider_payment_id = p_payment_id,
      payment_method = p_payment_method,
      verified_at = case when v_new_status = 'verified' then now() else verified_at end
  where id = v_payment.id;

  if v_new_status = 'verified' then
    update public.reservations
    set status = 'confirmed'
    where id = v_payment.reservation_id
      and status = 'pending_payment';
  elsif v_new_status = 'cancelled' then
    update public.reservations
    set status = 'cancelled'
    where id = v_payment.reservation_id
      and status = 'pending_payment';
  end if;

  return jsonb_build_object('result', v_result);
end;
$$;

-- ---------------------------------------------------------------------------
-- Seed data (sample tables and a few joinable combinations)
-- Adjust table numbers/capacities to match your restaurant.
-- ---------------------------------------------------------------------------

insert into public.restaurant_tables (table_number, capacity, booking_channel, is_active)
values
  (1, 2, 'online', true),
  (2, 2, 'online', true),
  (3, 4, 'online', true),
  (4, 4, 'online', true),
  (5, 4, 'online', true),
  (6, 4, 'online', true)
on conflict (table_number) do nothing;

-- Example joinable combinations (two 4-seat tables).
insert into public.table_combinations (table_1_id, table_2_id, is_active)
select t1.id, t2.id, true
from public.restaurant_tables t1
join public.restaurant_tables t2 on t1.table_number = 3 and t2.table_number = 4
on conflict do nothing;

insert into public.table_combinations (table_1_id, table_2_id, is_active)
select t1.id, t2.id, true
from public.restaurant_tables t1
join public.restaurant_tables t2 on t1.table_number = 4 and t2.table_number = 5
on conflict do nothing;
