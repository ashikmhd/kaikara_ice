# Deployment Guide – Kaikara Ice Plant

This guide covers a fresh setup, publishing the app, installing it on iPhones,
updating it later, and routine maintenance.

| Item | Value |
|---|---|
| App URL | https://ashikmhd.github.io/kaikara_ice/ |
| GitHub repo | https://github.com/ashikmhd/kaikara_ice |
| Supabase project ref | `vlojgkspaxppubudybes` |
| Supabase API URL | `https://vlojgkspaxppubudybes.supabase.co` |
| Login email pattern | `username@mybills.app` |

---

## 1. Prerequisites

- A **Supabase** account (Free plan is enough).
- A **GitHub** account (Free plan; the repository must be **public** for Pages to work).
- An iPhone with **Safari**.

---

## 2. Supabase setup (one time)

### 2.1 Create the project
1. Go to supabase.com → **New project**.
2. Choose a region close to you (for example Mumbai) and set a strong database password. Keep it safe.

### 2.2 Run the database scripts, in this order
Open **SQL Editor → New query**. Paste one file, click **Run**, and repeat for the next.

| # | File | What it does |
|---|---|---|
| 1 | `supabase/01_setup.sql` | Tables, roles, security, invoice numbering, `create_invoice`, `cancel_invoice` |
| 2 | `supabase/02_orders.sql` | Orders, order numbering, convert to invoice, cancel returns orders to Pending |
| 3 | `supabase/03_date_format.sql` | Date format setting |
| 4 | `supabase/04_order_date_lines.sql` | Order number and date on each invoice line |
| 5 | `supabase/05_print_templates.sql` | Invoice print templates (drafts + one active), creates "Standard A4" |

All scripts are safe to run again and do not delete data.

### 2.3 Authentication settings
1. **Authentication → Sign In / Providers → Email**: keep Email enabled.
2. Turn **off** "Allow new users to sign up". Only users you create can log in.

### 2.4 Create users
**Authentication → Users → Add user → Create new user**
- Email: `username@mybills.app` (lowercase, for example `ashik@mybills.app`)
- Password: at least 6 characters
- Tick **Auto Confirm User**

A profile with the **Billing** role is created automatically.

### 2.5 Make the first admin
In the SQL Editor, run:
```sql
update public.profiles set role = 'admin' where username = 'ashik';
```
After that, roles can be changed inside the app (**Settings → Users**).

### 2.6 Get the API details
In **Project Settings → API Keys**, copy:
- the **Project URL** (`https://<project-ref>.supabase.co`)
- the **publishable / anon key** (`sb_publishable_...`)

> ⚠️ Never put the **service_role / secret key** in `index.html` or in GitHub.
> The publishable key is meant to be public. The data is protected by login plus Row Level Security.

---

## 3. Configure the app

At the top of the `<script>` in `index.html`:

```js
const CONFIG = {
  supabaseUrl: 'https://vlojgkspaxppubudybes.supabase.co',
  supabaseKey: 'sb_publishable_...',
  loginDomain: 'mybills.app'
};
```

Only change these if you move to a different Supabase project.
If you change `loginDomain`, every user's email in Supabase must use the new domain.

---

## 4. Publish on GitHub Pages

1. Open the repository → **Add file → Upload files**.
2. Upload `index.html` and `icon.png` to the **root** of the repository, not inside a folder.
   The docs and `supabase/` folder can be uploaded too.
3. **Commit changes**.
4. Go to **Settings → Pages**. Under Source choose **Deploy from a branch**, pick **main** and **/ (root)**, then **Save**.
5. After 1–2 minutes the app is live at **https://ashikmhd.github.io/kaikara_ice/**.

The Pages status and any build errors are shown under the repository's **Actions** tab.

---

## 5. Install on each iPhone

1. Open the app URL in **Safari**. Other browsers on iPhone can't add it as a full-screen app.
2. Log in with the **username only** (for example `ashik`).
3. Tap **Share → Add to Home Screen → Add**.
4. Open it from the Home Screen icon. It runs full screen and stays logged in.

**First run (admin):** Settings → Business details → Settings → Invoice templates (logo, title, paper) → Masters (customers, items, prices) → make a test order and convert it.

**Thermal printer (80 mm):** make a template with paper "80 mm thermal receipt" and make it active. Share the PDF to the printer's app (most Bluetooth thermal printers have an iPhone app that prints PDFs) or use AirPrint if the printer supports it.

---

## 6. Updating the app

### App changes (`index.html`)
1. Upload the new `index.html` to the repository, replacing the old one, and commit.
2. Wait 1–2 minutes for GitHub Pages to publish.
3. On each phone, close the app fully (swipe it away) and reopen it.
   If the old version still shows, open the URL once in Safari and pull down to refresh.

### Database changes
New features may come with a new numbered script in `supabase/`
(for example `05_....sql`). **Run the SQL first, then upload `index.html`.**
Scripts are only ever added and never edited after they have been run.

### Changing the Home Screen name or icon
iPhone keeps the old name and icon. Remove the Home Screen icon
(long-press → Remove App → Delete from Home Screen) and add it again from Safari.
Your data is not affected.

---

## 7. User management

| Task | How |
|---|---|
| Add a user | Supabase → Authentication → Users → Add user (`name@mybills.app`, Auto Confirm) |
| Make admin / billing | App → Settings → Users → Role |
| Disable a user | App → Settings → Users → untick Active (they are logged out of data immediately) |
| User changes own password | App → Settings → My account |
| Reset a forgotten password | Run the SQL below |

**Reset a password (SQL Editor):**
```sql
update auth.users
set encrypted_password = extensions.crypt('NewPassword123', extensions.gen_salt('bf')),
    email_confirmed_at = coalesce(email_confirmed_at, now())
where email = 'ashik@mybills.app';
```
It should report **1 row affected**. If it reports 0, check the exact email with
`select email from auth.users;`

---

## 8. Backups

The Supabase **Free plan does not include automatic daily backups**. Export the data yourself regularly, for example weekly:

- **Easy way:** Supabase → **Table Editor** → open each table (`customers`, `items`,
  `customer_prices`, `orders`, `order_lines`, `invoices`, `invoice_lines`, `business_settings`)
  → **Export → CSV**. Keep the files in a safe folder or cloud drive.
- **Full copy (technical):** use `pg_dump` with the connection string from
  **Project Settings → Database**.

---

## 9. Free plan notes

- **Pausing:** Supabase pauses Free projects that get too little database activity over 7 days.
  Daily use of the app keeps it active. If it is paused, open the Supabase dashboard,
  select the project and click **Resume project**. Data is kept.
- **GitHub Pages** is free for public repositories. The code is visible to anyone, but it
  contains no secrets. Data is only visible after logging in.
- **Netlify or Cloudflare Pages** can host the same two files instead, if you ever want a private repository.

---

## 10. Troubleshooting

| Problem | Check |
|---|---|
| "Wrong username or password" | Email in Supabase must be exactly `username@mybills.app` and confirmed. Reset the password with the SQL in §7. |
| "Your user profile was not found" | Run `insert into public.profiles (id, username) select id, split_part(email,'@',1) from auth.users on conflict do nothing;` |
| "Your account is disabled" | An admin re-enables it in Settings → Users, or set `active = true` in `profiles`. |
| Orders tab shows an error | `02_orders.sql` has not been run. |
| Saving the date format fails | `03_date_format.sql` has not been run. |
| "Templates are not set up yet" | `05_print_templates.sql` has not been run. PDFs still work using the standard layout. |
| "The active template cannot be edited" | This is by design. Open it → **Make a copy to edit** → change the draft → **Make active**. |
| Print preview stays on "Preparing…" | The preview library loads from the internet the first time. Check the connection and reopen. |
| "No price set for … for: …" | Add that item's price for the customer in Masters → Prices. |
| Invoice/order number repeats error | The format restarts monthly but has no `{MM}`. Fix the format in Settings. |
| App shows the old version | Close the app fully, reopen it, or refresh once in Safari. |
| Blank screen / "Could not load" | No internet, or a CDN library was blocked. Reopen when online. |
| GitHub Pages link gives 404 | The repo must be public, `index.html` must be in the root, and Pages must be set to main / root. |
