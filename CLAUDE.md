# CLAUDE.md

Guidance for Claude Code (and any developer) working in this repository.

## What this is

**Kaikara Ice Plant**: a private order and invoice web app used on a few iPhones as a
Home Screen web app. The front end is **one static file** (`index.html`) hosted on
GitHub Pages. The back end is **Supabase** (Postgres + Auth + Row Level Security).
There is no server code, build step or package.json.

- Live URL: https://ashikmhd.github.io/kaikara_ice/
- Supabase project ref: `vlojgkspaxppubudybes`
- Users: a handful of people, Indian business, INR, financial year starts in April.

## Files

```
index.html          entire app: HTML + CSS + vanilla JS (no framework)
icon.png            180×180 apple-touch-icon
supabase/NN_*.sql   database scripts, run in numeric order in the Supabase SQL Editor
README.md           user-facing overview
DEPLOYMENT.md       setup / deploy / maintenance runbook
```

## Hard rules

1. **Never** put the Supabase `service_role` / secret key in any file. Only the
   publishable key (`sb_publishable_...`) goes in `index.html`. The repo is public.
2. **Business rules live in the database**, not only in the UI. Keep them there:
   - Invoice and order rows are written **only** through `security definer` RPCs.
     `authenticated` has `SELECT` only on `invoices`, `invoice_lines`, `orders`, `order_lines`.
   - Rates are always read from `customer_prices` on the server. The client sends only `item_id` and `qty`.
   - An item with no price for the customer is **blocked** (no default price fallback).
   - Numbers are issued by `invoice_counters` inside the same transaction, after validation, so
     failed saves don't use up a number and numbers are never reused.
3. **Database changes go in a new numbered script** (`supabase/05_*.sql`, …). Never edit a
   script that has already been run in production. Scripts must be **idempotent**
   (`if not exists`, `create or replace`, `drop policy if exists`) and must end by
   revoking `public, anon` on new functions and granting `execute` to `authenticated`.
   Internal helpers (prefix `_`) get no grants at all.
4. Tell the user to **run the SQL before uploading the new `index.html`**.
5. Keep `index.html` a **single self-contained file**. Libraries only from jsDelivr, pinned:
   `@supabase/supabase-js@2`, `jspdf@2.5.2`, `jspdf-autotable@3.8.4`.

## Database overview

Tables (all RLS-enabled):

| Table | Notes |
|---|---|
| `profiles` | `id` = `auth.users.id`, `username`, `full_name`, `role` (`admin`/`billing`), `active`. Created by the `on_auth_user_created` trigger. |
| `business_settings` | Single row `id = 1`: business details, `invoice_prefix`, `invoice_format` (must contain `{SEQ}`), `seq_padding`, `reset_period` (`yearly`/`monthly`/`never`), `fy_start_month`, `order_prefix`, `date_format`. |
| `customers`, `items` | Unique on `lower(trim(name))`. Use `active = false` instead of deleting. `items.tax_rate` is reserved for GST. |
| `customer_prices` | PK `(customer_id, item_id)`, `price`. |
| `orders`, `order_lines` | `status`: `pending` / `invoiced` / `cancelled`. `invoice_id`/`invoice_no` are set when invoiced. Lines store the rate at order time (for display only). |
| `invoices`, `invoice_lines` | Customer and item details are copied at billing time. `status`: `active` / `cancelled`. `invoice_no` is stored on the header and on every line. Lines converted from orders carry `order_id`, `order_no`, `order_date`. Tax columns are kept at 0 (GST not enabled yet). |
| `invoice_counters` | `period_key` → `last_no`. Keys: `FY2026-27` / `2026-12` / `ALL` for invoices, `ORDER-FY2026-27` for orders. No client access. |

Access helpers: `is_active_user()` and `is_admin()` (security definer, used in policies).
Masters, prices and settings: everyone reads, only admin writes. Profiles: user sees self; admin sees and updates all.

RPCs used by the app:

| Function | Who | Purpose |
|---|---|---|
| `create_invoice(p_customer_id, p_invoice_date, p_lines jsonb, p_notes)` → `{id, invoice_no, grand_total}` | active user | Direct invoice. `p_lines = [{item_id, qty}]`. |
| `cancel_invoice(p_invoice_id, p_reason)` | admin | Sets cancelled; linked orders go back to `pending`. |
| `preview_invoice_number(p_date)` → text | active user | Next number, without using it up. |
| `create_order(...)` → `{id, order_no, total}` | active user | |
| `update_order(p_order_id, ...)` | admin or creator | Pending only; lines are replaced. |
| `cancel_order(p_order_id, p_reason)` | admin or creator | Pending only. |
| `convert_orders_to_invoice(p_order_ids bigint[], p_invoice_date)` | active user | All orders must be pending and for the **same customer**. Locks the rows. Each order line becomes one invoice line (sorted by order date), stamped with the order no/date. Calls `create_invoice` internally. |

Errors are raised with `raise exception '<human message>'`. The app shows `error.message` directly, so keep the messages user-friendly.

## Front-end structure (`index.html`)

Plain functions that render into `#view`, with global state in `S`. Main sections, in file order:
`CONFIG` → helpers (`esc`, `money`, `fmtDate`, `dateField`, `toast`, `fetchAll`, `load*`) →
boot/login → shell and tabs (`new`, `orders`, `invoices`, `masters` [admin], `settings`) →
New order/invoice (`renderBill`, `saveBill`) → Invoices (`renderInvoices`, `openInvoice`) →
PDF (`buildPdf`, `sharePdf`, `amountInWords`) → Orders (`renderOrders`, `drawPending`,
`openConvert`, `openOrder`) → Masters (customers, items, prices, CSV import) → Settings → modal.

Conventions and gotchas:
- **Always escape** user data with `esc()` when building HTML strings.
- **Login:** the username is turned into `${username}@${CONFIG.loginDomain}` for `signInWithPassword`.
- **Dates:** the database uses ISO `YYYY-MM-DD`; display always goes through `fmtDate()`
  (uses `S.settings.date_format`, default `DD/MM/YYYY`). Date inputs use `dateField(id, value)`,
  which overlays a formatted label on a transparent native `<input type="date">`.
- **Money:** `money()` shows `₹` in the UI. The PDF uses `Rs.` because the built-in jsPDF fonts have no ₹ glyph.
- **iOS share sheet:** `navigator.share` needs a fresh user gesture. Build the PDF **synchronously**
  in the click handler (data already loaded); never `await` a network call before `share()`.
- **Supabase row limit:** use `fetchAll()` (paged `.range()`) for masters and prices.
- **PostgREST `or()` filters:** strip `, ( ) * % \ "` from search terms (see `loadInvoiceList`).
- New quantity lines default to `'1'`.
- Inputs use `font-size:16px` so iOS doesn't zoom on focus. Respect `env(safe-area-inset-*)`.
- Invoice PDF toggle "Show order date column" is **off by default** and is not remembered.

## Testing changes

There is no test suite. Before handing over a change:
1. **SQL:** run the script twice against a local Postgres with a stub `auth` schema
   (`auth.users`, `auth.uid()` reading `request.jwt.claim.sub`, roles `anon`/`authenticated`),
   then exercise the RPCs as admin, billing and anon (expect permission errors for anon and for
   billing on admin actions).
2. **App:** load `index.html` in a 390×844 mobile viewport (Playwright) with Supabase requests
   mocked by routing `https://<ref>.supabase.co/**`. Click through login → order → convert →
   invoice → PDF download, and check there are no `pageerror`s.
3. Render a generated PDF to an image and check the layout (columns, totals, no overlapping text).

## Roadmap / known next steps

- GST: use `items.tax_rate`, CGST+SGST vs IGST based on `customers.state` vs `business_settings.state`;
  fill `invoice_lines.tax_amount` and `invoices.tax_total` in `create_invoice`.
- Reports (sales by customer/date range).
- An optional keep-alive to avoid Supabase Free plan pausing.
