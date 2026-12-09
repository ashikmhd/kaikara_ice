# Kaikara Ice Plant – Orders & Invoices

A small private web app for taking orders and making invoices on iPhone.
It is installed on the Home Screen from Safari, keeps all data in Supabase,
and is hosted for free on GitHub Pages. Nothing goes through the App Store.

**App link:** https://ashikmhd.github.io/kaikara_ice/

---

## Features

**Orders**
- Save orders during the day (customer, items, quantity; quantity starts at 1).
- Pending orders are grouped by customer, with tick boxes per order and per customer.
- Convert selected orders into **one invoice per customer**.
  Each order line becomes its own invoice line, carrying its order number and date.
- Edit or cancel pending orders (billing users: own orders only; admins: any).

**Invoices**
- Create invoices from orders or directly.
- Rates always come from the customer's price list. **Items with no price for that customer are blocked.**
- Invoice numbers are issued by the database: never duplicated, never reused, saved permanently on every line.
- Share the invoice as an A4 PDF (WhatsApp, email, Files) or download it.
- PDF switch **"Show order date column"** (off by default).
- Admins can cancel an invoice (reason required). Orders billed in it go back to Pending.

**Invoice print templates (admin)**
- Settings → **Invoice templates**: design the printed invoice with a **live preview**.
- Paper: **A4**, **A5**, or **80 mm thermal receipt**. Normal or large text.
- Optional **logo** and **signature** image, left or centred header, title (INVOICE by default, or TAX INVOICE / BILL / custom), colour.
- Column switches (#, order date, HSN, unit, rate), amount in words, notes, bank details, terms & conditions, footer, copy label (ORIGINAL / DUPLICATE).
- **Drafts:** one template is *Active* (used for every PDF). Edits are made on a draft copy, and **Make active** switches over. The previous template is kept, so you can switch back any time.
- **Print preview** on every invoice, with a choice of template.

**Masters (admin)**
- Customers, items, and a price list per customer.
- Copy prices from another customer.
- CSV import for customers, items and prices.

**Settings**
- Invoice number format, prefix, number of digits and restart rule (yearly / monthly / never).
- Order number prefix.
- Date format (default `DD/MM/YYYY`).
- Business details printed on the PDF (name, address, GSTIN, bank details, footer).
- Users: set a role (Admin / Billing), disable a user, change your own password.

**GST** is not active yet. The database already has tax columns (kept at 0), ready to enable later.

---

## Roles

| | Admin | Billing |
|---|---|---|
| Create orders and invoices | ✓ | ✓ |
| Convert orders to invoices | ✓ | ✓ |
| Edit / cancel pending orders | any | own only |
| Cancel invoices | ✓ | – |
| Customers, items, prices | ✓ | – |
| Invoice templates | ✓ | – (uses the active one) |
| Settings and users | ✓ | own password only |

---

## How it is built

| Part | What it is |
|---|---|
| `index.html` | The whole app: plain HTML, CSS and JavaScript in one file, with no build step |
| `icon.png` | Home Screen icon (180 × 180) |
| Supabase | Postgres database, login, and Row Level Security |
| GitHub Pages | Free hosting for `index.html` and `icon.png` |
| Libraries (CDN) | `@supabase/supabase-js@2`, `jspdf@2.5.2`, `jspdf-autotable@3.8.4`, `pdfjs-dist@3.11.174` (preview only, loaded on demand) |

All business rules (prices, blocking, numbering, roles) are enforced **in the database**,
not only in the app. See [`CLAUDE.md`](CLAUDE.md) for the technical details.

---

## Repository layout

```
index.html                     the app
icon.png                       Home Screen icon
README.md                      this file
DEPLOYMENT.md                  setup, deployment, upgrades, maintenance
CLAUDE.md                      technical notes for developers and Claude Code
supabase/
  01_setup.sql                 tables, roles, security, invoices, numbering
  02_orders.sql                orders and conversion to invoices
  03_date_format.sql           date format setting
  04_order_date_lines.sql      order number and date on each invoice line
  05_print_templates.sql       invoice print templates with drafts
```

---

## Login

Users log in with a **username** only (for example `ashik`).
In Supabase each user is stored as `username@mybills.app`. No email is ever sent to it.

---

## CSV import formats

The first row must contain the column names.

**Customers:** `name` is required. Optional columns: `address`, `city`, `state`, `pincode`, `gstin`, `phone`, `email`.
```
name,city,phone
ABC Traders,Kochi,9876543210
```

**Items:** `name` is required. Optional columns: `unit` (default `Nos`), `hsn_code`.
```
name,unit
Ice Block 50kg,Block
```

**Prices:** `customer`, `item` and `price` are required. Customer and item names must match the masters exactly.
```
customer,item,price
ABC Traders,Ice Block 50kg,120
```

Customers and items that already exist are skipped. Prices are added or updated.

---

## Invoice number format

| Token | Example |
|---|---|
| `{PREFIX}` | `INV` |
| `{FY}` | `2026-27` (the financial year start month is set in Settings, April by default) |
| `{YYYY}` / `{YY}` | `2026` / `26` |
| `{MM}` | `12` |
| `{SEQ}` | `0001` (required) |

The default `{PREFIX}/{FY}/{SEQ}` gives `INV/2026-27/0001`, restarting every financial year.
Order numbers use `ORD/{FY}/{SEQ}` (the prefix can be changed in Settings).

---

## Setup and deployment

See **[DEPLOYMENT.md](DEPLOYMENT.md)**.
