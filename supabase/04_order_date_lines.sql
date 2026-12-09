-- =====================================================================
--  INVOICE APP - UPGRADE 3: ORDER DATE ON EACH INVOICE LINE
--  Run once in Supabase: SQL Editor -> New query -> paste -> Run
--  (Safe to run again. Existing invoices are not changed.)
--
--  * invoice_lines gets order_id, order_no, order_date
--  * Converting orders no longer combines the same item into one line:
--    every order line becomes its own invoice line, sorted by order date,
--    carrying that order's number and date.
-- =====================================================================

alter table public.invoice_lines add column if not exists order_id   bigint references public.orders(id) on delete set null;
alter table public.invoice_lines add column if not exists order_no   text;
alter table public.invoice_lines add column if not exists order_date date;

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
  v_inv_id bigint;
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

  -- one invoice line per order line, in order-date order
  select jsonb_agg(jsonb_build_object('item_id', l.item_id, 'qty', l.qty)
                   order by o.order_date, o.id, l.line_no)
    into v_lines
    from public.order_lines l join public.orders o on o.id = l.order_id
   where o.id = any(v_ids);

  select string_agg(order_no, ', ' order by order_date, id) into v_nos
    from public.orders where id = any(v_ids);

  v_res := public.create_invoice(v_cust, coalesce(p_invoice_date, current_date), v_lines, 'Orders: ' || v_nos);
  v_inv_id := (v_res->>'id')::bigint;

  -- stamp each invoice line with its order number and date (same ordering as above)
  update public.invoice_lines il
     set order_id = s.oid, order_no = s.order_no, order_date = s.order_date
    from (select row_number() over (order by o.order_date, o.id, l.line_no) as rn,
                 o.id as oid, o.order_no, o.order_date
            from public.order_lines l join public.orders o on o.id = l.order_id
           where o.id = any(v_ids)) s
   where il.invoice_id = v_inv_id and il.line_no = s.rn;

  update public.orders
     set status = 'invoiced', invoice_id = v_inv_id, invoice_no = v_res->>'invoice_no'
   where id = any(v_ids);

  return v_res;
end;
$$;

revoke all on function public.convert_orders_to_invoice(bigint[], date) from public, anon;
grant execute on function public.convert_orders_to_invoice(bigint[], date) to authenticated;
