-- =====================================================================
--  INVOICE APP - UPGRADE 1: ORDERS
--  Run once in Supabase: SQL Editor -> New query -> paste -> Run
--  (Your existing data is not touched. Safe to run again.)
--
--  Adds:
--    orders, order_lines           orders saved before billing
--    create_order / update_order / cancel_order
--    convert_orders_to_invoice     selected pending orders of ONE customer
--                                  -> one invoice (same items added together)
--  Changes:
--    cancel_invoice                cancelling an invoice made from orders
--                                  puts those orders back to Pending
--  Rules:
--    * Order number: ORD/2026-27/0001 (prefix editable in Settings),
--      restarts every financial year, never reused.
--    * Items without a price for the customer are blocked on orders too.
--    * When converting, rates come from the CURRENT price list.
--    * Billing users can edit/cancel their own pending orders;
--      admins can edit/cancel any pending order.
-- =====================================================================

alter table public.business_settings
  add column if not exists order_prefix text not null default 'ORD';


-- ---------------------------------------------------------------------
-- TABLES
-- ---------------------------------------------------------------------
create table if not exists public.orders (
  id             bigint generated always as identity primary key,
  order_no       text not null unique,
  order_date     date not null default current_date,
  customer_id    bigint not null references public.customers(id) on delete restrict,
  customer_name  text not null,
  total          numeric(14,2) not null default 0,
  notes          text,
  status         text not null default 'pending'
                 check (status in ('pending','invoiced','cancelled')),
  invoice_id     bigint references public.invoices(id) on delete set null,
  invoice_no     text,
  cancelled_at   timestamptz,
  cancel_reason  text,
  created_by     uuid references public.profiles(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists orders_status_idx  on public.orders (status, customer_id);
create index if not exists orders_invoice_idx on public.orders (invoice_id);
create index if not exists orders_date_idx    on public.orders (order_date desc);

create table if not exists public.order_lines (
  id         bigint generated always as identity primary key,
  order_id   bigint not null references public.orders(id) on delete cascade,
  line_no    int    not null,
  item_id    bigint not null references public.items(id) on delete restrict,
  item_name  text   not null,
  unit       text,
  qty        numeric(12,3) not null check (qty > 0),
  rate       numeric(12,2) not null check (rate >= 0),
  amount     numeric(14,2) not null,
  unique (order_id, line_no)
);
create index if not exists order_lines_order_idx on public.order_lines (order_id);

drop trigger if exists trg_orders_updated on public.orders;
create trigger trg_orders_updated before update on public.orders
  for each row execute function public.set_updated_at();


-- ---------------------------------------------------------------------
-- ORDER NUMBER (internal)
-- ---------------------------------------------------------------------
create or replace function public._next_order_number(p_date date)
returns text
language plpgsql security definer set search_path = public
as $$
declare
  s         public.business_settings;
  v_year    int := extract(year  from p_date)::int;
  v_month   int := extract(month from p_date)::int;
  v_fystart int;
  v_fy      text;
  v_seq     int;
begin
  select * into s from public.business_settings where id = 1;
  v_fystart := case when v_month >= s.fy_start_month then v_year else v_year - 1 end;
  v_fy := case when s.fy_start_month = 1 then v_fystart::text
               else v_fystart || '-' || lpad(((v_fystart + 1) % 100)::text, 2, '0') end;

  insert into public.invoice_counters as c (period_key, last_no)
  values ('ORDER-FY' || v_fy, 1)
  on conflict (period_key) do update set last_no = c.last_no + 1
  returning c.last_no into v_seq;

  return coalesce(nullif(trim(s.order_prefix), ''), 'ORD') || '/' || v_fy || '/' ||
         case when length(v_seq::text) >= s.seq_padding then v_seq::text
              else lpad(v_seq::text, s.seq_padding, '0') end;
end;
$$;


-- ---------------------------------------------------------------------
-- WRITE ORDER LINES (internal): validates everything first, then saves.
-- Returns the order total.
-- ---------------------------------------------------------------------
create or replace function public._write_order_lines(p_order_id bigint, p_customer_id bigint, p_lines jsonb)
returns numeric
language plpgsql security definer set search_path = public
as $$
declare
  v_line    jsonb;
  v_item    public.items;
  v_qty     numeric;
  v_price   numeric;
  v_amount  numeric;
  v_total   numeric := 0;
  v_no      int := 0;
  v_missing text[] := '{}';
  v_cname   text;
begin
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item to the order';
  end if;
  select name into v_cname from public.customers where id = p_customer_id;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_item from public.items where id = (v_line->>'item_id')::bigint and active;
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
    raise exception 'No price set for % for: %', v_cname, array_to_string(v_missing, ', ');
  end if;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_no := v_no + 1;
    select * into v_item from public.items where id = (v_line->>'item_id')::bigint;
    select price into v_price from public.customer_prices
     where customer_id = p_customer_id and item_id = v_item.id;
    v_qty    := (v_line->>'qty')::numeric;
    v_amount := round(v_qty * v_price, 2);
    v_total  := v_total + v_amount;
    insert into public.order_lines (order_id, line_no, item_id, item_name, unit, qty, rate, amount)
    values (p_order_id, v_no, v_item.id, v_item.name, v_item.unit, v_qty, v_price, v_amount);
  end loop;
  return v_total;
end;
$$;


-- ---------------------------------------------------------------------
-- CREATE ORDER
--   supabase.rpc('create_order', { p_customer_id, p_order_date, p_lines:[{item_id,qty}], p_notes })
--   -> { id, order_no, total }
-- ---------------------------------------------------------------------
create or replace function public.create_order(
  p_customer_id bigint, p_order_date date, p_lines jsonb, p_notes text default null)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_cust  public.customers;
  v_date  date := coalesce(p_order_date, current_date);
  v_id    bigint;
  v_no    text;
  v_total numeric;
begin
  if not public.is_active_user() then raise exception 'Not authorised'; end if;
  select * into v_cust from public.customers where id = p_customer_id and active;
  if not found then raise exception 'Customer not found or inactive'; end if;

  insert into public.orders (order_no, order_date, customer_id, customer_name, notes, created_by)
  values ('TEMP-' || gen_random_uuid(), v_date, v_cust.id, v_cust.name, nullif(trim(p_notes), ''), auth.uid())
  returning id into v_id;

  v_total := public._write_order_lines(v_id, v_cust.id, p_lines);   -- validates; error rolls back
  v_no := public._next_order_number(v_date);                         -- number only after validation
  update public.orders set order_no = v_no, total = v_total where id = v_id;

  return jsonb_build_object('id', v_id, 'order_no', v_no, 'total', v_total);
end;
$$;


-- ---------------------------------------------------------------------
-- UPDATE ORDER (pending only)
-- ---------------------------------------------------------------------
create or replace function public.update_order(
  p_order_id bigint, p_customer_id bigint, p_order_date date, p_lines jsonb, p_notes text default null)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_ord   public.orders;
  v_cust  public.customers;
  v_total numeric;
begin
  if not public.is_active_user() then raise exception 'Not authorised'; end if;
  select * into v_ord from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if v_ord.status <> 'pending' then raise exception 'Only pending orders can be edited'; end if;
  if not public.is_admin() and v_ord.created_by is distinct from auth.uid() then
    raise exception 'You can only edit your own orders';
  end if;
  select * into v_cust from public.customers where id = p_customer_id and active;
  if not found then raise exception 'Customer not found or inactive'; end if;

  delete from public.order_lines where order_id = v_ord.id;
  v_total := public._write_order_lines(v_ord.id, v_cust.id, p_lines);
  update public.orders
     set customer_id = v_cust.id, customer_name = v_cust.name,
         order_date = coalesce(p_order_date, order_date),
         notes = nullif(trim(p_notes), ''), total = v_total
   where id = v_ord.id;

  return jsonb_build_object('id', v_ord.id, 'order_no', v_ord.order_no, 'total', v_total);
end;
$$;


-- ---------------------------------------------------------------------
-- CANCEL ORDER (pending only)
-- ---------------------------------------------------------------------
create or replace function public.cancel_order(p_order_id bigint, p_reason text)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_ord public.orders;
begin
  if not public.is_active_user() then raise exception 'Not authorised'; end if;
  select * into v_ord from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if v_ord.status <> 'pending' then raise exception 'Only pending orders can be cancelled'; end if;
  if not public.is_admin() and v_ord.created_by is distinct from auth.uid() then
    raise exception 'You can only cancel your own orders';
  end if;
  update public.orders
     set status = 'cancelled', cancelled_at = now(), cancel_reason = nullif(trim(p_reason), '')
   where id = v_ord.id;
end;
$$;


-- ---------------------------------------------------------------------
-- CONVERT ORDERS -> ONE INVOICE (all orders must be the same customer)
--   supabase.rpc('convert_orders_to_invoice', { p_order_ids:[1,2,3], p_invoice_date:'2026-12-10' })
--   -> { id, invoice_no, grand_total }
-- ---------------------------------------------------------------------
create or replace function public.convert_orders_to_invoice(p_order_ids bigint[], p_invoice_date date)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_ids    bigint[];
  v_cnt    int;
  v_ncust  int;
  v_cust   bigint;
  v_lines  jsonb;
  v_nos    text;
  v_res    jsonb;
begin
  if not public.is_active_user() then raise exception 'Not authorised'; end if;
  select array_agg(distinct x) into v_ids from unnest(p_order_ids) x where x is not null;
  if v_ids is null then raise exception 'Select at least one order'; end if;

  -- lock the orders so two phones cannot convert the same order
  perform 1 from public.orders where id = any(v_ids) for update;

  select count(*), count(distinct customer_id), min(customer_id)
    into v_cnt, v_ncust, v_cust
    from public.orders where id = any(v_ids) and status = 'pending';

  if v_cnt <> cardinality(v_ids) then
    raise exception 'Some selected orders are no longer pending. Refresh and try again.';
  end if;
  if v_ncust <> 1 then
    raise exception 'All selected orders must be for the same customer';
  end if;

  -- same item across orders -> one line, quantities added
  select jsonb_agg(jsonb_build_object('item_id', item_id, 'qty', qty) order by first_seen)
    into v_lines
    from (select l.item_id, sum(l.qty) as qty, min(o.order_date::text || lpad(o.id::text, 12, '0') || lpad(l.line_no::text, 4, '0')) as first_seen
            from public.order_lines l join public.orders o on o.id = l.order_id
           where o.id = any(v_ids)
           group by l.item_id) s;

  select string_agg(order_no, ', ' order by order_date, id) into v_nos
    from public.orders where id = any(v_ids);

  v_res := public.create_invoice(v_cust, coalesce(p_invoice_date, current_date), v_lines, 'Orders: ' || v_nos);

  update public.orders
     set status = 'invoiced', invoice_id = (v_res->>'id')::bigint, invoice_no = v_res->>'invoice_no'
   where id = any(v_ids);

  return v_res;
end;
$$;


-- ---------------------------------------------------------------------
-- CANCEL INVOICE (replaces the earlier version):
-- orders that were converted into it go back to Pending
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
  update public.orders
     set status = 'pending', invoice_id = null, invoice_no = null
   where invoice_id = p_invoice_id and status = 'invoiced';
end;
$$;


-- ---------------------------------------------------------------------
-- SECURITY
-- ---------------------------------------------------------------------
alter table public.orders      enable row level security;
alter table public.order_lines enable row level security;

revoke all on public.orders, public.order_lines from anon, authenticated;
grant select on public.orders      to authenticated;
grant select on public.order_lines to authenticated;

drop policy if exists orders_select on public.orders;
create policy orders_select on public.orders for select to authenticated
  using (public.is_active_user());
drop policy if exists order_lines_select on public.order_lines;
create policy order_lines_select on public.order_lines for select to authenticated
  using (public.is_active_user());

revoke all on function public._next_order_number(date)                       from public, anon, authenticated;
revoke all on function public._write_order_lines(bigint, bigint, jsonb)      from public, anon, authenticated;
revoke all on function public.create_order(bigint, date, jsonb, text)        from public, anon;
revoke all on function public.update_order(bigint, bigint, date, jsonb, text) from public, anon;
revoke all on function public.cancel_order(bigint, text)                     from public, anon;
revoke all on function public.convert_orders_to_invoice(bigint[], date)      from public, anon;
revoke all on function public.cancel_invoice(bigint, text)                   from public, anon;
grant execute on function public.create_order(bigint, date, jsonb, text)        to authenticated;
grant execute on function public.update_order(bigint, bigint, date, jsonb, text) to authenticated;
grant execute on function public.cancel_order(bigint, text)                     to authenticated;
grant execute on function public.convert_orders_to_invoice(bigint[], date)      to authenticated;
grant execute on function public.cancel_invoice(bigint, text)                   to authenticated;
