# Tatkal X digital store

Responsive storefront with Google customer sign-in, wallet and UPI product checkout, and an email/password admin dashboard at `/admin`.

## Run locally

1. Create a Supabase project.
2. In the Supabase SQL Editor, run [`supabase/setup.sql`](./supabase/setup.sql). You can rerun it to restore missing Software seed products, add product photo/download and VPS/proxy plan fields, and apply timed offers, claim review, payment, free-item transfer, audit, wallet, UPI order verification, UTR uniqueness, settings, and delivery schema/RPCs.
3. Fill in `.env.local` using the blank, commented template in that file. The local server loads `.env.local` first and then `.env`; Vercel uses its project Environment Variables. Guest checkout and server-side alert/email functions also need server-only credentials; never expose or commit their values.
4. In Supabase Authentication, enable the Google provider for customers and configure its Google OAuth client. Add the Supabase callback URL shown in the provider setup to your Google OAuth client's authorized redirect URIs. Add `http://localhost:3000` and your deployed store URL to Supabase's allowed redirect URLs.
5. In Supabase Authentication, create your admin account with the email and password you will use to sign in. Confirm the email if email confirmation is enabled.
6. Add that user's UUID and email to `public.admin_users` using the SQL Editor:

   ```sql
   insert into public.admin_users (id, email)
   values ('AUTH_USER_UUID', 'you@example.com');
   ```

   Find the UUID in **Authentication → Users**. Only accounts listed in this table are authorized to administer the store. Keep database access to this table restricted to the Supabase dashboard/SQL Editor.
7. Run `npm install`, then `npm start`; open `http://localhost:3000` or `http://localhost:3000/admin`.
8. Sign in at `/admin`, open **Settings → Payment settings**, and set your UPI ID and payee name, upload an optional PNG/JPG/WebP QR image, and enable the payment methods you accept. QR image uploads are public-read so customers can load them; only authenticated store admins can upload or change them. Checkout generates exact-amount QR codes from the saved UPI ID and payee settings.

Products and store settings are public-read. Customers can only read their own wallet, transactions, top-up requests, orders, and coupons. Wallet balances and coupon records cannot be changed through direct table writes: purchases, spin results, coupon validation, top-up approvals, refunds, and admin adjustments run through Supabase RPC functions. Coupons apply only to QR/UPI payments; wallet purchases continue to charge the full product price through the existing wallet RPC. Product and rental payment UTRs must be 12 digits; wallet top-up UTRs accept 6 to 64 characters. UTRs cannot be reused across product payments or wallet top-ups. Admins can approve or reject pending UPI product orders.

Product selling price, optional MRP, rating, review count, sold count, and stats visibility are editable in the admin product form. The selling price is saved to both `selling_price` and the existing checkout `price` field. For an existing database, run [`supabase/product-pricing-stats-migration.sql`](./supabase/product-pricing-stats-migration.sql) in the Supabase SQL Editor; it backfills `selling_price` from `price` and leaves product prices unchanged. Fresh installs also get these columns from `supabase/setup.sql`.

For UPI product-payment countdowns and late UTR review, run [`supabase/product-payment-expiry-migration.sql`](./supabase/product-payment-expiry-migration.sql) in the Supabase SQL Editor after `setup.sql`. It creates payment orders before the customer pays, enforces UTR validation/uniqueness and expiry server-side, and schedules expiration every minute when `pg_cron` is available. The singleton `public.payment_timer_config` row defaults to a 10-minute payment window and a 5-minute grace period; configure it in the SQL Editor. If `pg_cron` is unavailable, schedule `public.expire_pending_product_payments()` to run every minute. Wallet payments remain immediate.

For database-backed coupons, run [`supabase/checkout-coupon-migration.sql`](./supabase/checkout-coupon-migration.sql) in the Supabase SQL Editor after the payment-expiry migration, then run [`supabase/spin-coupon-cooldown-migration.sql`](./supabase/spin-coupon-cooldown-migration.sql). These migrations create customer-owned coupon records, server-selected Spin & Win prizes (one spin per user per rolling 24 hours), coupon validation limits, and database-backed admin prize settings. Copied coupon codes are hidden and marked on the customer's account so they do not reappear after a refresh. For QR/UPI orders, the server calculates the final amount from the product price and the coupon record. Wallet purchases remain full-price through the existing wallet RPC. A coupon is reserved when a payment order is created, released after a rejected UPI payment or an unpaid order's grace period, and remains consumed after a successful purchase. Legacy coupons saved in browser storage are not trusted or transferable; the storefront clears them and displays a one-time notice.

For direct Claim-to-Buy Software offers, run [`supabase/offer-qr-checkout-migration.sql`](./supabase/offer-qr-checkout-migration.sql) after `setup.sql`, `software-pnr-plans-migration.sql`, `product-payment-expiry-migration.sql`, `checkout-coupon-migration.sql`, `order-requests-migration.sql`, and all existing UTR and unified Order Requests migrations in `supabase/migrations`. Admins can set a per-customer offer claim limit in **Admin → Offers**. The server calculates the paid quantity total, creates an unpaid timed UPI order, and the storefront submits UTRs through the existing product-payment verification RPC. Orders stay pending verification until an admin reviews them; for an offer order, enter one license key per line in the admin request before completing it. No payment is auto-approved.

## Order Requests

For UTR-verified Software and VPS requests, run [`supabase/order-requests-migration.sql`](./supabase/order-requests-migration.sql) after `setup.sql`, `product-payment-expiry-migration.sql`, and `checkout-coupon-migration.sql` (in that order). It adds the `unpaid` → `new` → `completed` / `rejected` lifecycle, amount/UTR/payment/completion timestamps, a private `order_delivery` table, admin-only list/detail/save/complete/reject RPCs, customer-owned order delivery, UTR rate limiting, and a database-generated encryption key. License keys and VPS passwords are encrypted with AES-256 before they are stored; only the admin detail RPC and the owning customer’s completed-order RPC decrypt them. Do not delete `private.order_delivery_secrets`; losing that key makes saved credentials unrecoverable. Unpaid and pending-payment orders are hidden from admins; eligible new requests with a UTR appear under **Order Requests**.

### Used Keys

After `setup.sql` and `order-requests-migration.sql` are installed, run [`supabase/security-admin-authorization-migration.sql`](./supabase/security-admin-authorization-migration.sql). It allowlists email-signup metadata to the customer's name, keeps admin membership in the server-managed `admin_users` table, and removes client write access to that table. Admin RPCs must continue to verify `public.is_store_admin()` on the database.

After `order-requests-migration.sql`, run [`supabase/used-keys-migration.sql`](./supabase/used-keys-migration.sql) in the Supabase SQL Editor. It creates private encrypted key inventory and admin-only management RPCs, server-priced UPI QR payment orders, UTR-time stock reservation, rejection release, and completed-owner-only delivery. The storefront hides expired, hidden, reserved, and sold stock. No coupon value is accepted for these orders, and the database rejects attempts to change their price or attach a coupon. The license key inventory uses AES-256 encryption and a keyed duplicate fingerprint; back up `private.order_delivery_secrets` securely.

After that, run [`supabase/used-keys-live-products-migration.sql`](./supabase/used-keys-live-products-migration.sql). Used Keys cards read the current Software name and image from the linked product, while order lists/details and completed customer orders read the current name. Product photo/name edits carry through without a separate Used Key upload or copy.

Run [`supabase/used-keys-multi-key-migration.sql`](./supabase/used-keys-multi-key-migration.sql) after the live-products migration to enable explicit hidden status, per-key bulk details, and key IDs in Order Requests.

Then run [`supabase/used-keys-validity-days-migration.sql`](./supabase/used-keys-validity-days-migration.sql). It preserves existing inventory and encrypted key data, fixes ambiguous ID references, and stores each key’s total validity in days. New and bulk-added keys use the selected Software product’s current Download Link; no per-key link is needed.

For Used Keys inventory countdowns, then run [`supabase/used-keys-auto-validity-migration.sql`](./supabase/used-keys-auto-validity-migration.sql) and [`supabase/used-keys-sold-validity-migration.sql`](./supabase/used-keys-sold-validity-migration.sql). These calculate unsold remaining days from `expiry_at` at 11:00 AM Asia/Kolkata and freeze `sold_validity_days` when a key is sold. Finally, run [`supabase/used-keys-legacy-expiry-cutover-migration.sql`](./supabase/used-keys-legacy-expiry-cutover-migration.sql) once to preserve legacy unsold keys’ current remaining days from `expires_on`; its migration marker prevents resetting the countdown if it is run again.

### Demo Keys

After [`supabase/demo-keys-migration.sql`](./supabase/demo-keys-migration.sql), run [`supabase/demo-custom-software-migration.sql`](./supabase/demo-custom-software-migration.sql) in the Supabase SQL Editor. It creates the custom-software RPC and notifies PostgREST to reload its schema cache. In **Admin → Demo Keys**, choose any existing Software product (including demo-only products such as STARLINK) or select **Custom** to enter a new demo-only software name. Add that demo's download link, key, panel username, panel password, and optional photo; panel credentials are encrypted and shown only after a successful claim or in the signed-in customer's My Orders. Custom demo-only entries are excluded from the paid Software storefront and use the supplied key artwork when no photo is set. After guest checkout and Inventory Stock Toggle are installed, run [`supabase/migrations/20261203132000_demo_panel_access_unlimited_claims.sql`](./supabase/migrations/20261203132000_demo_panel_access_unlimited_claims.sql). If Admin → Demo Keys reports that `admin_save_custom_demo_key_with_access` is missing from the schema cache, run this latest migration and reload PostgREST. It removes per-email and per-device demo claim caps and allows repeat claims; the general API request throttle remains.

### Software PNR plans

After the guest-checkout prerequisites above except guest checkout itself, run [`supabase/software-pnr-plans-migration.sql`](./supabase/software-pnr-plans-migration.sql) before installing guest checkout. The guest checkout migration depends on the plan columns created here. It adds 2, 4, and 6 PNR / 30-day prices, optional per-plan MRP, and per-plan availability switches. Existing Software prices are copied into all three plans; no products or orders are deleted. In **Admin → Software**, edit each plan's rate and availability. New Software products also need at least one enabled plan with a price. The storefront displays the lowest enabled price and collects the selected plan before checkout.

Signed-in UPI and wallet purchases, plus guest UPI checkout, read the selected plan's amount from the database. Orders retain the plan label and price snapshot; admin order lists show the selected plan, and existing payment verification and key-delivery controls remain in place.

### Windows VPS RAM options

After installing the Software PNR plan migration and one guest-checkout route, run [`supabase/windows-vps-ram-options-migration.sql`](./supabase/windows-vps-ram-options-migration.sql). In **Admin → Windows VPS**, select Windows and set the price and availability for each 4 GB, 8 GB, 16 GB, and 32 GB option. Customers can choose an enabled, priced RAM size when they purchase; signed-in, wallet, and guest checkout use the current database price and save the selected RAM size on the order.

### Guest checkout and delivery

After the setup, order-request, Used Key, Rental, Demo Key, and Software PNR prerequisites above, install guest checkout using **one** of these alternatives:

- Run [`supabase/guest-checkout-migration.sql`](./supabase/guest-checkout-migration.sql) once as the monolithic migration; or
- Run [`supabase/guest-checkout-1-tables-trigger.sql`](./supabase/guest-checkout-1-tables-trigger.sql), [`supabase/guest-checkout-2-guest-functions.sql`](./supabase/guest-checkout-2-guest-functions.sql), [`supabase/guest-checkout-3-admin-functions.sql`](./supabase/guest-checkout-3-admin-functions.sql), and [`supabase/guest-checkout-4-reject-refund-grants.sql`](./supabase/guest-checkout-4-reject-refund-grants.sql) in that order.

Do not run both alternatives as part of a fresh install: they install overlapping functions and schema changes. The split files are explicitly intended to be run once, in order, after a backup. Guest checkout makes account ownership nullable only for explicitly marked guest orders, adds private token-protected order lookups, and extends the existing admin verification flow to guest and other paid product orders. The Demo Key claim caps in this base migration are removed by the demo panel access migration described above. Demo email addresses are checked for a deliverable MX domain and common disposable providers.

Configure these server-only values in `.env` for local use and in each Vercel environment:

- `GUEST_HASH_SECRET`: a randomly generated secret with at least 32 characters. It is used to HMAC email, device, and IP identifiers before storing demo-abuse records. If it is missing or too short, the server logs the configuration reason and customers see “Checkout is temporarily unavailable. Please contact support.”
- `RESEND_API_KEY`: an API key from Resend.
- `RESEND_FROM_EMAIL`: a sender address verified in Resend, for example `Tatkal X <orders@your-verified-domain.example>`.
- `PUBLIC_SITE_URL`: the public HTTPS origin used to build guest tracking links in payment confirmation emails.
- `SUPABASE_SERVICE_ROLE_KEY`: required by the guest API and must remain server-only.

Guest orders use UPI QR and UTR review. A token-protected tracking link is shown after payment details are submitted and emailed to the customer; delivery secrets appear on the tracking page only after completion. Guest orders are linked to an account only after the account email is confirmed. Free guest demos do not require a UTR and are sent after the daily eligibility checks. If an order email fails, the admin panel shows a retry action; the order remains recorded. Do not send the service-role key, Resend key, or hash secret to the browser.

The storefront is public-read: visitors can browse categories, products, prices, and details without signing in. Customers are asked to sign in or register only for account purchases and account features; guest checkout remains available from eligible Buy buttons. Email registration collects first and last name, email, password, and password confirmation (minimum 8 characters), then verifies the email with a six-digit OTP. After verification, the customer is signed in and returned to the product or account action they requested. The account menu displays the saved customer name.

In Supabase, configure email OTP and custom SMTP:

1. Open **Authentication → Sign In / Providers → Email** (called **Email** under **Authentication → Providers** in some dashboard versions). Keep the Email provider enabled and turn **Confirm email** on.
2. Open **Authentication → Email Templates → Confirm signup**. Use `{{ .Token }}` in the message body so the customer receives the six-digit OTP; do not make this a confirmation-link-only template.
3. In **Authentication → Sign In / Providers → Email**, set **Email OTP Expiration** to your desired validity window (Supabase's default is one hour). Match the template copy to this duration. The storefront's resend action has a 60-second cooldown and shows the remaining time.
4. Open **Authentication → SMTP Settings** (the dashboard's `/auth/smtp` page). Enable **Custom SMTP** and enter your provider's SMTP host, port, username, password, sender email, and sender name. For Resend, use `smtp.resend.com`, username `resend`, and a Resend API key as the SMTP password; for Brevo, use `smtp-relay.brevo.com`, your Brevo SMTP login, and the SMTP key (not the general API key). Use the secure port/TLS mode recommended by the provider, verify the sender/domain there, and save. Keep credentials only in the Supabase dashboard, never in browser code.
5. Add every store origin (including localhost for development) to **Authentication → URL Configuration → Redirect URLs** so OAuth and password-reset links continue to return to the site.

Registration name metadata is sanitized by `security-admin-authorization-migration.sql`; rerun that migration in the SQL Editor for projects where it was previously applied so first and last names are retained.

On the Login tab, **Remember me** remains checked by default. Without it, the auth session is stored for the current browser session; with it, the saved session expires after 30 days.

### Official channel popup settings

After the other required migrations, run [`supabase/channel-settings-migration.sql`](./supabase/channel-settings-migration.sql) in the Supabase SQL Editor. It seeds WhatsApp at 7,000 followers and Telegram at 4,500 with the existing channel links. In **Admin → Settings → Channel Settings**, update each positive whole-number follower count and its HTTPS channel link, then save. The homepage popup reads these public values from `/api/channel-stats`; timestamps are displayed in IST, and a reminder appears when a follower count has not changed for seven days. The API caches results on the server for five minutes and uses the last available values if a refresh fails. Channel table access is restricted; admin reads and writes are authorized by database RPCs. No Telegram bot token or auto-sync configuration is used.

In **Admin → Used Keys**, each inventory row represents one independent key; the same Software product can have any number of keys. Add a key using the existing Software dropdown, key, price, and validity in days. For bulk add, choose the Software once and enter one tab-separated row per key in the bulk box: `KEY<TAB>PRICE<TAB>DAYS`. Filter by Software or search software/key/link in inventory. The customer-facing card uses the linked Software product’s image; missing or failed images show a default, and cards can be sorted by price or validity. The regular price comes from the selected Software product’s MRP (or its current price if no MRP is set). A submitted valid UTR reserves only that key, rejection releases it, and completion starts the key’s validity and marks it sold. Telegram order alerts include the current software name, key ID, remaining days, amount, and UTR.

The storefront already provides the payment QR/UPI settings and exact checkout amount. Submitting a 12-digit UTR changes the eligible Software/VPS request to `new`; without a submitted UTR it remains `unpaid`. Both the legacy **Orders** list and **Order Requests** hide orders with status `unpaid` or `pending_payment`; eligible `new` requests with a UTR appear under **Order Requests**. Rejected customers can submit a different valid UTR for the same order. Order UTR submissions are limited to five attempts per customer per hour. Other existing product categories and wallet purchases keep their existing fulfillment paths.

### Telegram order alerts

After a successful UTR submission changes a Software/VPS order to `new`, the storefront sends only its order ID and signed-in session to `/api/notify-order`. The Vercel function verifies the session, reads the order and customer details from Supabase, and sends the Telegram message. Orders without a valid UTR or in any other status are ignored. A private database table claims each order once, preventing duplicate alerts even if the request is repeated.

After running `supabase/order-requests-migration.sql`, run [`supabase/telegram-order-alerts-migration.sql`](./supabase/telegram-order-alerts-migration.sql) in the Supabase SQL Editor. Add these Vercel environment variables for the deployments you use:

- `TELEGRAM_BOT_TOKEN`: token for the Roshan Admin Alerts bot.
- `TELEGRAM_CHAT_ID`: the admin chat ID where alerts should arrive.
- `TELEGRAM_TEST_SECRET`: a long random secret used only to authorize the test message route.
- `SUPABASE_URL` and `SUPABASE_ANON_KEY`: the same project URL and public anon key used by the storefront.
- `SUPABASE_SERVICE_ROLE_KEY`: the Supabase service-role/secret key, used only by the serverless function. Never add it to frontend code or expose it in a `NEXT_PUBLIC_`/browser variable.

To test Telegram delivery, send a `POST` request to `/api/notify-order` with JSON `{"test":true}` and header `x-telegram-test-secret: <TELEGRAM_TEST_SECRET>`. The endpoint sends a test message but does not access or modify an order.

The order table stores one product name and a quantity per order, so an alert includes that product name and quantity. The Telegram call is best-effort: a failure is logged and does not undo or block the order submission.

#### Telegram alert test checklist

1. Send the test request above and confirm **Roshan Admin Alerts** receives it.
2. Submit a valid UTR for a Software/VPS order. Confirm the order reaches **New** and one Telegram message includes its database-backed customer, product, amount, UTR, and payment time.
3. Start another checkout and do not submit a UTR. Confirm it remains unpaid and no Telegram alert arrives.
4. For a failure check, temporarily use an invalid bot token and submit a fresh valid UTR. Confirm the order still succeeds for the customer and a Telegram failure appears in the Vercel function logs. Restore the correct token afterward; the same order will not be retried automatically.

### Inventory stock toggles

After the Used Keys, Demo Keys, Rental, and one guest-checkout route above, run [`supabase/inventory-stock-toggle-migration.sql`](./supabase/inventory-stock-toggle-migration.sql). It may be applied before optional channel or Telegram migrations. It adds independent stock flags for Used and Demo keys, admin-only stock controls for those inventories, out-of-stock status in customer listings, and a database trigger that rechecks current stock when a UTR is submitted. Product stock continues to use `products.in_stock` and `products.stock_status` with the existing admin-only RLS policy. New key inventory defaults to in stock. Do not execute this migration against a project until its prerequisites have been installed.

To manage finished rental IDs, run [`supabase/migrations/20261203123800_admin_delete_expired_rental_accounts.sql`](./supabase/migrations/20261203123800_admin_delete_expired_rental_accounts.sql) after the Rental migration. Admins can remove available or expired IDs from inventory; active rentals are protected. Removed IDs are disabled rather than physically deleted so previous rental orders retain their history.

For Rental Software controls, run [`supabase/migrations/20261203135000_rental_product_admin_controls.sql`](./supabase/migrations/20261203135000_rental_product_admin_controls.sql) after the Rental and Inventory Stock Toggle migrations. Admins can toggle the product's stock flag even when its rental-ID inventory is empty, edit its daily rate, or remove it from new rental listings. Removing a rental product disables its rental listing while preserving its account records, active rentals, and order history.

In the admin **Rental Software** panel, choose software and enter one **Rental key name**, or use **Bulk add** with one key name per line. Rental usernames and passwords are not collected or required. Each name is encrypted through the existing `admin_add_rental_accounts` RPC; the inventory counts refresh after a successful save.

After [`supabase/migrations/20261203142800_rental_stock_flag_availability.sql`](./supabase/migrations/20261203142800_rental_stock_flag_availability.sql), rental listing availability is controlled only by the admin stock flag; account counts remain informational. If payment is approved while no rental key is available, the order stays in **Rental Software → Rental Order Requests** for manual key delivery. The admin can enter a key name there to complete the one-day delivery; the key is encrypted and delivered through the normal rental order flow.

After [`supabase/migrations/20261203150000_rental_stock_count_display.sql`](./supabase/migrations/20261203150000_rental_stock_count_display.sql), admin and customer rental cards use the same available/rented account counts. Available keys are hidden as **Out of stock** while the stock flag is off and return to the count when it is turned back on; no keys are deleted. With the stock flag on and no enabled keys, customers still see the one-day rental action plus a **0 keys added** note for manual fulfillment.

All order mutations and private delivery reads go through authenticated Supabase RPCs, with `auth.uid()` ownership checks and `is_store_admin()` checks; direct client access to `order_delivery` and the encryption key is revoked. The browser uses Supabase bearer-token authorization rather than cookie authentication, so cross-site form requests cannot attach the customer/admin JWT (CSRF). SQL parameters are bound by PostgREST, database functions validate UTRs, URLs, numeric fields and lengths, and rendered customer/admin values are HTML-escaped.

### Order-request test checklist

Run these checks using two customer accounts and one account listed in `public.admin_users`:

1. Start a Software/VPS checkout and stop before entering a UTR. Confirm the customer sees **Payment Pending**, while **Admin → Order Requests** and the existing **Orders** list do not show it.
2. Submit an empty, non-numeric, or non-12-digit UTR. Confirm it is rejected. Submit the same valid UTR on another order (or a wallet top-up) and confirm the duplicate is rejected. Repeat invalid submissions until the hourly limit is reached and confirm further attempts are blocked.
3. Submit an unused 12-digit UTR. Confirm the customer sees **Payment verification pending** and the admin **New** tab shows the request with its amount, customer, UTR, and payment time.
4. As admin, save partial delivery details and reopen the request to confirm draft persistence. Complete a Software request with all three required fields or a VPS request with IP, port, username, password, and storage. Confirm the customer can see/copy the software key and download, or reveal/copy the VPS password and see its storage.
5. Reject another new request with a reason. Confirm the customer sees that reason and can resubmit a different 12-digit UTR; verify that the request returns to the **New** tab.
6. Sign in as the second customer and attempt to load the first customer's order through `my_orders`; confirm it is absent. Confirm the second customer cannot invoke the first customer's delivery through any customer RPC. Before an order is completed, verify that customer responses contain no license key, download link, or VPS credentials.

## Deploy to Vercel

Import this GitHub repository as a Vercel project with the repository root as the project root and no build command. Add the environment variables listed above for each Vercel environment you use. `SUPABASE_SERVICE_ROLE_KEY`, `GUEST_HASH_SECRET`, `RESEND_API_KEY`, and Telegram credentials must remain server-only and must never be exposed in frontend code. Vercel serves the storefront and admin page from `public/`, exposes the public configuration endpoint at `/api/config`, and deploys the endpoints under `/api/` as serverless functions. Add your deployed store URL to Supabase's allowed redirect URLs and configure the Google OAuth redirect URLs as described above.

## Supabase SQL execution order

For a fresh database, run the root-level SQL files below in the listed order from the Supabase SQL Editor. Take a database backup before applying migrations to an existing production database.

1. [`supabase/setup.sql`](./supabase/setup.sql) — always first.
2. [`supabase/product-payment-expiry-migration.sql`](./supabase/product-payment-expiry-migration.sql).
3. [`supabase/checkout-coupon-migration.sql`](./supabase/checkout-coupon-migration.sql).
4. [`supabase/order-requests-migration.sql`](./supabase/order-requests-migration.sql).
5. [`supabase/security-admin-authorization-migration.sql`](./supabase/security-admin-authorization-migration.sql).
6. [`supabase/used-keys-migration.sql`](./supabase/used-keys-migration.sql).
7. [`supabase/used-keys-live-products-migration.sql`](./supabase/used-keys-live-products-migration.sql).
8. [`supabase/used-keys-multi-key-migration.sql`](./supabase/used-keys-multi-key-migration.sql).
9. [`supabase/used-keys-validity-days-migration.sql`](./supabase/used-keys-validity-days-migration.sql).
10. [`supabase/used-keys-auto-validity-migration.sql`](./supabase/used-keys-auto-validity-migration.sql).
11. [`supabase/used-keys-sold-validity-migration.sql`](./supabase/used-keys-sold-validity-migration.sql).
12. [`supabase/used-keys-legacy-expiry-cutover-migration.sql`](./supabase/used-keys-legacy-expiry-cutover-migration.sql) — run once, after the preceding Used Keys migrations.
13. [`supabase/demo-keys-migration.sql`](./supabase/demo-keys-migration.sql).
14. [`supabase/demo-custom-software-migration.sql`](./supabase/demo-custom-software-migration.sql).
15. [`supabase/software-pnr-plans-migration.sql`](./supabase/software-pnr-plans-migration.sql).
16. Guest checkout: run either [`supabase/guest-checkout-migration.sql`](./supabase/guest-checkout-migration.sql) once, or run the split scripts [`supabase/guest-checkout-1-tables-trigger.sql`](./supabase/guest-checkout-1-tables-trigger.sql), [`supabase/guest-checkout-2-guest-functions.sql`](./supabase/guest-checkout-2-guest-functions.sql), [`supabase/guest-checkout-3-admin-functions.sql`](./supabase/guest-checkout-3-admin-functions.sql), and [`supabase/guest-checkout-4-reject-refund-grants.sql`](./supabase/guest-checkout-4-reject-refund-grants.sql) in that order. Never run both alternatives.
17. [`supabase/windows-vps-ram-options-migration.sql`](./supabase/windows-vps-ram-options-migration.sql) — run after Software PNR and one guest-checkout route.
18. [`supabase/inventory-stock-toggle-migration.sql`](./supabase/inventory-stock-toggle-migration.sql) — run after one guest-checkout route.
19. [`supabase/channel-settings-migration.sql`](./supabase/channel-settings-migration.sql).
20. [`supabase/telegram-order-alerts-migration.sql`](./supabase/telegram-order-alerts-migration.sql) — requires order requests.
21. [`supabase/migrations/20261121054743_upi_utr_pending_verification_fix.sql`](./supabase/migrations/20261121054743_upi_utr_pending_verification_fix.sql) — guest UTR verification and screenshot flow.
22. [`supabase/migrations/20261121065000_guest_order_tracking_account_linking.sql`](./supabase/migrations/20261121065000_guest_order_tracking_account_linking.sql) — secure guest tracking and verified-email order linking. Apply after the guest checkout SQL.
23. [`supabase/migrations/20261203123800_admin_delete_expired_rental_accounts.sql`](./supabase/migrations/20261203123800_admin_delete_expired_rental_accounts.sql) — admin controls for removing available or expired rental IDs.
24. [`supabase/migrations/20261203132000_demo_panel_access_unlimited_claims.sql`](./supabase/migrations/20261203132000_demo_panel_access_unlimited_claims.sql) — run after guest checkout and Inventory Stock Toggle; stores encrypted panel credentials and removes per-customer daily demo claim caps.
25. [`supabase/migrations/20261203135000_rental_product_admin_controls.sql`](./supabase/migrations/20261203135000_rental_product_admin_controls.sql) — run after the Rental and Inventory Stock Toggle migrations; enables rental product edit, stock-toggle, and safe remove controls.
26. [`supabase/migrations/20261203142800_rental_stock_flag_availability.sql`](./supabase/migrations/20261203142800_rental_stock_flag_availability.sql) — rental stock-flag availability, orders without inventory keys, and manual rental-key delivery.
27. [`supabase/migrations/20261203150000_rental_stock_count_display.sql`](./supabase/migrations/20261203150000_rental_stock_count_display.sql) — matching admin/customer rental key counts and out-of-stock count display.

[`supabase/product-pricing-stats-migration.sql`](./supabase/product-pricing-stats-migration.sql) is only needed for an existing database that does not already have those columns; fresh installs get them from `setup.sql`. [`supabase/migrations/20261112084600_used_key_utr_pending_payment_fix.sql`](./supabase/migrations/20261112084600_used_key_utr_pending_payment_fix.sql) is a targeted Used Key payment-recovery fix, not a standard fresh-install migration; apply it only when that specific recovery applies to the production data. Files in `supabase/backup/`, `supabase/scratch-run/`, and `supabase/tests/` are backup, test, or assembly scripts and are not part of this production execution list.

## Favicon

The storefront and admin page load the shared favicon assets from the site root. Keep `favicon.ico`, `favicon-192.png`, `apple-touch-icon.png`, and `site.webmanifest` in `public/`; the static server exposes them at `/favicon.ico`, `/favicon-192.png`, `/apple-touch-icon.png`, and `/site.webmanifest`. `favicon.svg` is the editable vector source for the generated image files. After deploying a favicon change, open the direct icon URLs to confirm they load, then hard-refresh the site or clear Chrome's cached images and files if the old icon remains.

## Progressive Web App (PWA)

The storefront can be installed from supported browsers over HTTPS (localhost is also supported for development). `public/manifest.json` defines the app name, standalone display, dark navy colors, and 192x192/512x512 icons. The root-scoped `public/service-worker.js` caches same-origin static assets and the offline page only; page navigations, `/api/` requests, and admin/login/checkout/order/payment paths are always network-only. The install control appears when Chrome offers an install prompt. On iPhone/iPad, use **Share → Add to Home Screen**.

The app icons in `public/icons/` are derived from `public/favicon.svg`. To regenerate them from the existing logo PNG, install Pillow with `python -m pip install Pillow`, then run this from the project root:

```python
from pathlib import Path
from PIL import Image

source = Image.open("public/favicon-192.png").convert("RGBA")
icons = Path("public/icons")
icons.mkdir(parents=True, exist_ok=True)
source.save(icons / "icon-192.png", format="PNG", optimize=True)
source.resize((512, 512), Image.Resampling.LANCZOS).save(
    icons / "icon-512.png", format="PNG", optimize=True
)
```

Keep the logo artwork inside the central 80% safe area for maskable use. Verify `/manifest.json`, `/icons/icon-192.png`, `/icons/icon-512.png`, `/service-worker.js`, and `/offline.html` after deployment. In Chrome DevTools, check **Application → Manifest** and **Application → Service Workers**, then use Lighthouse's installability/PWA checks. Install prompts are browser-controlled and may not appear when the app is already installed or its install criteria are not met.

Admins can review top-ups and pending UPI product payments, refund orders once, and add or deduct customer balances with an audit note. In each product editor, admins can upload a JPG, PNG, WebP, or GIF photo (up to 5 MB) and set that product's HTTP/HTTPS download link. Product photos are public; download links are kept in an admin-only table and are delivered when a wallet purchase succeeds or a UPI payment is approved. Products without a download link continue to use manual order delivery.

Product and settings changes are reflected on the store through Supabase Realtime and periodic refresh.

Admins can create, schedule, edit, disable, and delete timed offers from **Admin → Offers**. Customers see a one-time popup for each new active offer and can reopen current offers from the navbar. Offer writes are protected by Supabase admin-only RLS policies and database validation; anonymous customers can read only enabled offers within their scheduled start/end window.

Claim-enabled Software offers require an admin-configured paid/free quantity. A customer submits a WhatsApp-sharing screenshot (PNG/JPG/WebP, up to 2 MB); an admin reviews it before the paid-quantity order is created. The customer pays through the exact-amount UPI QR and submits a 12-digit UTR, which is checked for reuse. After the existing admin payment verification marks the order paid, an admin manually transfers the free quantity into the customer's orders. Screenshot data is private and is available only through the admin review RPC. Unreviewed claims, rejected-claim resubmissions, and unpaid offer orders expire after 24 hours. The setup script schedules the expiry RPC every five minutes using Supabase `pg_cron`; if the extension is unavailable in your project, configure an equivalent scheduled invocation before relying on automatic expiry. The SQL RPCs and RLS enforce customer ownership, one claim per offer/customer, screenshot/UTR uniqueness, and admin-only review and transfer. Recent-claim names are shown publicly only with customer consent and admin approval; the displayed benefit count is an admin-managed value and is not the actual claim total.

## Interface

The storefront and admin dashboard open in dark mode and share a light/dark preference saved in the browser. Their typography uses Sora for headings and Inter for body text. Cards use per-category accent colors, glassy gradients, layered shadows, and pointer-based 3D tilt; motion respects the device's reduced-motion preference. The visual effects use CSS and lightweight browser event handlers, with no additional visual libraries required.

## Order delivery

Wallet purchases without a product-level download link create orders with a pending fulfillment status. In **Admin → Orders**, select an order to save a delivery draft, paste delivery details (line breaks are preserved), optionally add an HTTPS/HTTP download link and customer note, then choose **Deliver**. Product-level download links are delivered automatically at purchase. The customer can open **My Orders** and view/copy details after delivery. Order delivery changes are performed by admin-only Supabase RPCs; customer order history uses a signed-in-owner RPC that withholds delivery fields until the order is delivered.

The checkout offers **Pay from Wallet**, **Scan QR (UPI)**, and **UPI ID / App**. Wallet payment uses the existing wallet purchase RPC and ignores coupons. QR/UPI submissions require a 12-digit UTR, create a pending-verification product order without deducting wallet balance, and show its payment and coupon details in **Admin → Orders**. The customer can track pending, approved, and rejected states in **My Orders**. Wallet top-ups remain a separate request flow.

## Environment

- `SUPABASE_URL`: Supabase project URL.
- `SUPABASE_ANON_KEY`: Supabase anon/public key. This key is safe to use in a browser because database access is restricted by RLS.
- `SUPABASE_SERVICE_ROLE_KEY`: server-only credential for guest checkout and other server endpoints; never expose it to browsers or commit the real value.
- `GUEST_HASH_SECRET`: random server-only secret of at least 32 characters used to protect guest abuse-prevention hashes.
- `RESEND_API_KEY`, `RESEND_FROM_EMAIL`: server-only Resend email configuration; the sender must be verified with Resend.
- `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`: server-only Telegram bot and destination configuration.
- `TELEGRAM_TEST_SECRET`: server-only secret required to send the test message.
- `PORT`: optional web server port (defaults to `3000`).

The six requested Software products are inserted by the setup script. The other categories start empty and can be populated in the admin panel. Windows VPS, Static Proxy, and Residential Proxies products can be organized into named plan sections with category-specific IP, data-size, OS, specification, IP-count, validity, stock, price, badge, and expandable detail fields; the storefront provides search, category-appropriate filters, section jumps, and the existing checkout.
