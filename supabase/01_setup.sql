-- =====================================================================
--  INVOICE APP - SUPABASE SETUP SCRIPT
--  Run this once in Supabase: SQL Editor -> New query -> paste -> Run
--
--  Creates:
--    profiles          users and their role (admin / billing)
--    business_settings your business details + invoice number format
--    customers         customer master
--    items             item master
--    customer_prices   selling price of each item for each customer
--    invoices          invoice header (invoice number stored here)
--    invoice_lines     invoice items (invoice number stored on every line)
--    invoice_counters  internal running numbers (not visible to the app)
--
--  Rules built in:
--    * Only logged-in, active users can read anything.
--    * Only admins can change masters, prices, settings, users.
--    * Billing users can create and view invoices only.
--    * An invoice is blocked if any item has no price for that customer.
--    * Prices are always taken from the price list on the server.
--    * Invoice numbers are issued by the database: never duplicated,
--      saved permanently on the invoice and its lines, never reused.
--    * GST columns exist but are kept at 0 for now (to be enabled later).
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. USERS / ROLES
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  username    text not null unique,
  full_name   text,
  role        text not null default 'billing' check (role in ('admin','billing')),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- Every new login created in Supabase gets a profile automatically.
-- Username = the part of the email before '@'  (ravi@mybills.app -> ravi)
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  insert into public.profiles (id, username)
  values (new.id, lower(split_part(new.email, '@', 1)))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Users created before this script was run
insert into public.profiles (id, username)
select id, lower(split_part(email, '@', 1)) from auth.users
on conflict (id) do nothing;

create or replace function public.is_active_user()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active);
$$;

create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.profiles
                 where id = auth.uid() and active and role = 'admin');
$$;


-- ---------------------------------------------------------------------
-- 2. SHARED HELPER: keep updated_at current
-- ---------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;


-- ---------------------------------------------------------------------
-- 3. BUSINESS SETTINGS (always exactly one row)
--
--  invoice_format tokens:
--    {PREFIX}  -> invoice_prefix            e.g. INV
--    {FY}      -> financial year            e.g. 2026-27
--    {YYYY}    -> 4-digit year of invoice   e.g. 2026
--    {YY}      -> 2-digit year              e.g. 26
--    {MM}      -> month                     e.g. 12
--    {SEQ}     -> running number, padded to seq_padding digits (required)
--  Default: {PREFIX}/{FY}/{SEQ}  ->  INV/2026-27/0001
--
--  reset_period: 'yearly'  = restart at 1 each financial year (default)
--                'monthly' = restart at 1 each month (use {MM} in format)
--                'never'   = never restart
-- ---------------------------------------------------------------------
create table if not exists public.business_settings (
  id              int primary key default 1 check (id = 1),
  business_name   text not null default 'My Business',
  address         text,
  city            text,
  state           text,
  pincode         text,
  phone           text,
  email           text,
  gstin           text,
  bank_details    text,
  footer_note     text default 'Thank you for your business.',
  invoice_prefix  text not null default 'INV',
  invoice_format  text not null default '{PREFIX}/{FY}/{SEQ}'
                  check (position('{SEQ}' in invoice_format) > 0),
  seq_padding     int  not null default 4 check (seq_padding between 1 and 10),
  reset_period    text not null default 'yearly'
                  check (reset_period in ('yearly','monthly','never')),
  fy_start_month  int  not null default 4 check (fy_start_month between 1 and 12),
  updated_at      timestamptz not null default now()
);

insert into public.business_settings (id) values (1) on conflict (id) do nothing;

drop trigger if exists trg_settings_updated on public.business_settings;
create trigger trg_settings_updated before update on public.business_settings
  for each row execute function public.set_updated_at();


-- ---------------------------------------------------------------------
-- 4. CUSTOMER MASTER
-- ---------------------------------------------------------------------
create table if not exists public.customers (
  id          bigint generated always as identity primary key,
  name        text not null check (length(trim(name)) > 0),
  address     text,
  city        text,
  state       text,
  pincode     text,
  gstin       text,
  phone       text,
  email       text,
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists customers_name_uq on public.customers (lower(trim(name)));

drop trigger if exists trg_customers_updated on public.customers;
create trigger trg_customers_updated before update on public.customers
  for each row execute function public.set_updated_at();


-- ---------------------------------------------------------------------
-- 5. ITEM MASTER
-- ---------------------------------------------------------------------
create table if not exists public.items (
  id          bigint generated always as identity primary key,
  name        text not null check (length(trim(name)) > 0),
  unit        text not null default 'Nos',
  hsn_code    text,
  tax_rate    numeric(5,2) not null default 0 check (tax_rate >= 0),  -- for GST later
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists items_name_uq on public.items (lower(trim(name)));

drop trigger if exists trg_items_updated on public.items;
create trigger trg_items_updated before update on public.items
  for each row execute function public.set_updated_at();


-- ---------------------------------------------------------------------
-- 6. PRICE LIST (customer x item)
-- ---------------------------------------------------------------------
create table if not exists public.customer_prices (
  customer_id  bigint not null references public.customers(id) on delete cascade,
  item_id      bigint not null references public.items(id) on delete cascade,
  price        numeric(12,2) not null check (price >= 0),
  updated_by   uuid default auth.uid() references public.profiles(id) on delete set null,
  updated_at   timestamptz not null default now(),
  primary key (customer_id, item_id)
);
create index if not exists customer_prices_item_idx on public.customer_prices (item_id);

drop trigger if exists trg_prices_updated on public.customer_prices;
create trigger trg_prices_updated before update on public.customer_prices
  for each row execute function public.set_updated_at();


-- ---------------------------------------------------------------------
-- 7. INVOICES (transactions)
-- ---------------------------------------------------------------------
create table if not exists public.invoice_counters (
  period_key  text primary key,      -- e.g. FY2026-27, 2026-12, ALL
  last_no     int not null
);

create table if not exists public.invoices (
  id                bigint generated always as identity primary key,
  invoice_no        text not null unique,          -- saved permanently
  seq_no            int  not null,
  period_key        text not null,
  invoice_date      date not null default current_date,
  customer_id       bigint not null references public.customers(id) on delete restrict,
  -- customer details copied at the time of billing
  customer_name     text not null,
  customer_address  text,
  customer_city     text,
  customer_state    text,
  customer_pincode  text,
  customer_gstin    text,
  customer_phone    text,
  subtotal          numeric(14,2) not null default 0,
  tax_total         numeric(14,2) not null default 0,   -- GST later
  grand_total       numeric(14,2) not null default 0,
  notes             text,
  status            text not null default 'active' check (status in ('active','cancelled')),
  cancelled_at      timestamptz,
  cancelled_by      uuid references public.profiles(id) on delete set null,
  cancel_reason     text,
  created_by        uuid references public.profiles(id) on delete set null,
  created_at        timestamptz not null default now()
);
create index if not exists invoices_date_idx     on public.invoices (invoice_date desc);
create index if not exists invoices_customer_idx on public.invoices (customer_id);

create table if not exists public.invoice_lines (
  id          bigint generated always as identity primary key,
  invoice_id  bigint not null references public.invoices(id) on delete cascade,
  invoice_no  text   not null,                       -- saved on every line too
  line_no     int    not null,
  item_id     bigint not null references public.items(id) on delete restrict,
  -- item details copied at the time of billing
  item_name   text   not null,
  unit        text,
  hsn_code    text,
  qty         numeric(12,3) not null check (qty > 0),
  rate        numeric(12,2) not null check (rate >= 0),
  amount      numeric(14,2) not null,
  tax_rate    numeric(5,2)  not null default 0,      -- GST later
  tax_amount  numeric(14,2) not null default 0,      -- GST later
  unique (invoice_id, line_no)
);
create index if not exists invoice_lines_invoice_idx on public.invoice_lines (invoice_id);
create index if not exists invoice_lines_no_idx      on public.invoice_lines (invoice_no);


-- ---------------------------------------------------------------------
-- 8. INVOICE NUMBERING (internal - not callable from the app)
-- ---------------------------------------------------------------------
create or replace function public._next_invoice_number(
  p_date date,
  out o_invoice_no text,
  out o_seq int,
  out o_period text)
language plpgsql security definer set search_path = public
as $$
declare
  s         public.business_settings;
  v_year    int := extract(year  from p_date)::int;
  v_month   int := extract(month from p_date)::int;
  v_fystart int;
  v_fy      text;
  v_seq     text;
begin
  select * into s from public.business_settings where id = 1;

  v_fystart := case when v_month >= s.fy_start_month then v_year else v_year - 1 end;
  v_fy := case when s.fy_start_month = 1 then v_fystart::text
               else v_fystart || '-' || lpad(((v_fystart + 1) % 100)::text, 2, '0') end;

  o_period := case s.reset_period
                when 'yearly'  then 'FY' || v_fy
                when 'monthly' then to_char(p_date, 'YYYY-MM')
                else 'ALL' end;

  -- the row lock taken here makes simultaneous invoices wait their turn
  insert into public.invoice_counters as c (period_key, last_no)
  values (o_period, 1)
  on conflict (period_key) do update set last_no = c.last_no + 1
  returning c.last_no into o_seq;

  v_seq := case when length(o_seq::text) >= s.seq_padding then o_seq::text
                else lpad(o_seq::text, s.seq_padding, '0') end;

  o_invoice_no := s.invoice_format;
  o_invoice_no := replace(o_invoice_no, '{PREFIX}', coalesce(s.invoice_prefix, ''));
  o_invoice_no := replace(o_invoice_no, '{FY}',     v_fy);
  o_invoice_no := replace(o_invoice_no, '{YYYY}',   to_char(p_date, 'YYYY'));
  o_invoice_no := replace(o_invoice_no, '{YY}',     to_char(p_date, 'YY'));
  o_invoice_no := replace(o_invoice_no, '{MM}',     to_char(p_date, 'MM'));
  o_invoice_no := replace(o_invoice_no, '{SEQ}',    v_seq);
end;
$$;

-- Preview of the next number (for the Settings page) - does not use it up
create or replace function public.preview_invoice_number(p_date date default current_date)
returns text
language plpgsql stable security definer set search_path = public
as $$
declare
  s         public.business_settings;
  v_year    int := extract(year  from p_date)::int;
  v_month   int := extract(month from p_date)::int;
  v_fystart int;
  v_fy      text;
  v_period  text;
  v_next    int;
  v_seq     text;
  v_no      text;
begin
  if not public.is_active_user() then raise exception 'Not authorised'; end if;
  select * into s from public.business_settings where id = 1;
  v_fystart := case when v_month >= s.fy_start_month then v_year else v_year - 1 end;
  v_fy := case when s.fy_start_month = 1 then v_fystart::text
               else v_fystart || '-' || lpad(((v_fystart + 1) % 100)::text, 2, '0') end;
  v_period := case s.reset_period
                when 'yearly'  then 'FY' || v_fy
                when 'monthly' then to_char(p_date, 'YYYY-MM')
                else 'ALL' end;
  select coalesce(max(last_no), 0) + 1 into v_next
    from public.invoice_counters where period_key = v_period;
  v_seq := case when length(v_next::text) >= s.seq_padding then v_next::text
                else lpad(v_next::text, s.seq_padding, '0') end;
  v_no := s.invoice_format;
  v_no := replace(v_no, '{PREFIX}', coalesce(s.invoice_prefix, ''));
  v_no := replace(v_no, '{FY}',     v_fy);
  v_no := replace(v_no, '{YYYY}',   to_char(p_date, 'YYYY'));
  v_no := replace(v_no, '{YY}',     to_char(p_date, 'YY'));
  v_no := replace(v_no, '{MM}',     to_char(p_date, 'MM'));
  v_no := replace(v_no, '{SEQ}',    v_seq);
  return v_no;
end;
$$;


-- ---------------------------------------------------------------------
-- 9. CREATE INVOICE  (the only way invoices are saved)
--
--  Called from the app as:
--    supabase.rpc('create_invoice', {
--      p_customer_id: 12,
--      p_invoice_date: '2026-12-10',
--      p_lines: [ {item_id: 3, qty: 10}, {item_id: 7, qty: 2.5} ],
--      p_notes: 'optional'
--    })
--  Returns: { "id": 45, "invoice_no": "INV/2026-27/0045", "grand_total": 1234.50 }
-- ---------------------------------------------------------------------
create or replace function public.create_invoice(
  p_customer_id  bigint,
  p_invoice_date date,
  p_lines        jsonb,
  p_notes        text default null)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_cust     public.customers;
  v_item     public.items;
  v_line     jsonb;
  v_qty      numeric;
  v_price    numeric;
  v_amount   numeric;
  v_missing  text[] := '{}';
  v_no       text;
  v_seq      int;
  v_period   text;
  v_date     date := coalesce(p_invoice_date, current_date);
  v_inv_id   bigint;
  v_line_no  int := 0;
  v_subtotal numeric := 0;
begin
  if not public.is_active_user() then
    raise exception 'Not authorised';
  end if;

  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item to the invoice';
  end if;

  select * into v_cust from public.customers where id = p_customer_id and active;
  if not found then
    raise exception 'Customer not found or inactive';
  end if;

  -- Pass 1: validate every line before anything is saved
  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_item from public.items
     where id = (v_line->>'item_id')::bigint and active;
    if not found then
      raise exception 'Item % not found or inactive', coalesce(v_line->>'item_id', '(blank)');
    end if;

    v_qty := (v_line->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then
      raise exception 'Quantity must be more than zero for %', v_item.name;
    end if;

    if not exists (select 1 from public.customer_prices
                    where customer_id = p_customer_id and item_id = v_item.id) then
      v_missing := v_missing || v_item.name;
    end if;
  end loop;

  if array_length(v_missing, 1) > 0 then
    raise exception 'No price set for % for: %', v_cust.name, array_to_string(v_missing, ', ');
  end if;

  -- Number is taken only after validation passes
  select o_invoice_no, o_seq, o_period into v_no, v_seq, v_period
    from public._next_invoice_number(v_date);

  insert into public.invoices (
    invoice_no, seq_no, period_key, invoice_date, customer_id,
    customer_name, customer_address, customer_city, customer_state,
    customer_pincode, customer_gstin, customer_phone, notes, created_by)
  values (
    v_no, v_seq, v_period, v_date, v_cust.id,
    v_cust.name, v_cust.address, v_cust.city, v_cust.state,
    v_cust.pincode, v_cust.gstin, v_cust.phone, nullif(trim(p_notes), ''), auth.uid())
  returning id into v_inv_id;

  -- Pass 2: save lines using the price list price
  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_line_no := v_line_no + 1;
    select * into v_item from public.items where id = (v_line->>'item_id')::bigint;
    select price into v_price from public.customer_prices
     where customer_id = p_customer_id and item_id = v_item.id;
    v_qty    := (v_line->>'qty')::numeric;
    v_amount := round(v_qty * v_price, 2);
    v_subtotal := v_subtotal + v_amount;

    insert into public.invoice_lines (
      invoice_id, invoice_no, line_no, item_id, item_name, unit, hsn_code,
      qty, rate, amount, tax_rate, tax_amount)
    values (
      v_inv_id, v_no, v_line_no, v_item.id, v_item.name, v_item.unit, v_item.hsn_code,
      v_qty, v_price, v_amount, 0, 0);
  end loop;

  update public.invoices
     set subtotal = v_subtotal, tax_total = 0, grand_total = v_subtotal
   where id = v_inv_id;

  return jsonb_build_object('id', v_inv_id, 'invoice_no', v_no, 'grand_total', v_subtotal);
end;
$$;


-- ---------------------------------------------------------------------
-- 10. CANCEL INVOICE (admin only; number is kept, never reused)
-- ---------------------------------------------------------------------
create or replace function public.cancel_invoice(p_invoice_id bigint, p_reason text)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'Only an admin can cancel invoices';
  end if;
  if p_reason is null or length(trim(p_reason)) = 0 then
    raise exception 'Please give a reason for cancelling';
  end if;
  update public.invoices
     set status = 'cancelled', cancelled_at = now(),
         cancelled_by = auth.uid(), cancel_reason = trim(p_reason)
   where id = p_invoice_id and status = 'active';
  if not found then
    raise exception 'Invoice not found or already cancelled';
  end if;
end;
$$;


-- ---------------------------------------------------------------------
-- 11. SECURITY: Row Level Security + permissions
-- ---------------------------------------------------------------------
alter table public.profiles          enable row level security;
alter table public.business_settings enable row level security;
alter table public.customers         enable row level security;
alter table public.items             enable row level security;
alter table public.customer_prices   enable row level security;
alter table public.invoices          enable row level security;
alter table public.invoice_lines     enable row level security;
alter table public.invoice_counters  enable row level security;   -- no policies = no access

-- Start from nothing, then grant only what is needed
revoke all on public.profiles, public.business_settings, public.customers, public.items,
              public.customer_prices, public.invoices, public.invoice_lines,
              public.invoice_counters
  from anon, authenticated;

grant select, update                 on public.profiles          to authenticated;
grant select, update                 on public.business_settings to authenticated;
grant select, insert, update, delete on public.customers         to authenticated;
grant select, insert, update, delete on public.items             to authenticated;
grant select, insert, update, delete on public.customer_prices   to authenticated;
grant select                         on public.invoices          to authenticated;
grant select                         on public.invoice_lines     to authenticated;

-- profiles: see yourself; admin sees and manages everyone
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_admin_update on public.profiles;
create policy profiles_admin_update on public.profiles for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- settings: everyone reads, admin edits
drop policy if exists settings_select on public.business_settings;
create policy settings_select on public.business_settings for select to authenticated
  using (public.is_active_user());
drop policy if exists settings_admin_update on public.business_settings;
create policy settings_admin_update on public.business_settings for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- masters + prices: everyone reads, admin writes
do $$
declare t text;
begin
  foreach t in array array['customers','items','customer_prices'] loop
    execute format('drop policy if exists %1$s_select on public.%1$s', t);
    execute format('create policy %1$s_select on public.%1$s for select to authenticated
                    using (public.is_active_user())', t);
    execute format('drop policy if exists %1$s_admin_insert on public.%1$s', t);
    execute format('create policy %1$s_admin_insert on public.%1$s for insert to authenticated
                    with check (public.is_admin())', t);
    execute format('drop policy if exists %1$s_admin_update on public.%1$s', t);
    execute format('create policy %1$s_admin_update on public.%1$s for update to authenticated
                    using (public.is_admin()) with check (public.is_admin())', t);
    execute format('drop policy if exists %1$s_admin_delete on public.%1$s', t);
    execute format('create policy %1$s_admin_delete on public.%1$s for delete to authenticated
                    using (public.is_admin())', t);
  end loop;
end $$;

-- invoices: everyone reads; writing only through create_invoice / cancel_invoice
drop policy if exists invoices_select on public.invoices;
create policy invoices_select on public.invoices for select to authenticated
  using (public.is_active_user());
drop policy if exists invoice_lines_select on public.invoice_lines;
create policy invoice_lines_select on public.invoice_lines for select to authenticated
  using (public.is_active_user());

-- functions: only what the app needs
revoke all on function public.handle_new_user()                       from public, anon, authenticated;
revoke all on function public._next_invoice_number(date)              from public, anon, authenticated;
revoke all on function public.create_invoice(bigint, date, jsonb, text) from public, anon;
revoke all on function public.cancel_invoice(bigint, text)            from public, anon;
revoke all on function public.preview_invoice_number(date)            from public, anon;
revoke all on function public.is_admin()                              from public, anon;
revoke all on function public.is_active_user()                        from public, anon;
grant execute on function public.create_invoice(bigint, date, jsonb, text) to authenticated;
grant execute on function public.cancel_invoice(bigint, text)            to authenticated;
grant execute on function public.preview_invoice_number(date)            to authenticated;
grant execute on function public.is_admin()                              to authenticated;
grant execute on function public.is_active_user()                        to authenticated;


-- =====================================================================
--  AFTER RUNNING: make yourself admin
--  1. Authentication -> Users -> Add user -> Create new user
--       Email: yourname@mybills.app   Password: ****   [x] Auto Confirm User
--  2. Run this line (change 'yourname'):
--
--       update public.profiles set role = 'admin' where username = 'yourname';
--
--  New users are 'billing' by default. Admins can change roles in the app.
-- =====================================================================
