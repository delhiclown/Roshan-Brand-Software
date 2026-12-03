const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const adminHtml = fs.readFileSync(path.join(root, 'public', 'admin.html'), 'utf8');
const homepage = fs.readFileSync(path.join(root, 'public', 'index.html'), 'utf8');
const guestOrderEmail = require('../api/guest-order-email');
const availabilityMigration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203142800_rental_stock_flag_availability.sql'),
  'utf8'
);
const countMigration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203150000_rental_stock_count_display.sql'),
  'utf8'
);
const migration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203123800_admin_delete_expired_rental_accounts.sql'),
  'utf8'
);
const productControlsMigration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203135000_rental_product_admin_controls.sql'),
  'utf8'
);

test('admin rental inventory lists each ID and only offers deletion for inactive rentals', () => {
  assert.match(adminHtml, /rpc\('admin_list_rental_accounts'\)/);
  assert.match(adminHtml, /Rental ID #\$\{escapeHtml\(accountId\)\}/);
  assert.match(adminHtml, /data-delete-rental-account="\$\{escapeHtml\(accountId\)\}"/);
  assert.match(adminHtml, /const active=Number\.isFinite\(expiry\)&&expiry>Date\.now\(\)/);
  assert.match(adminHtml, /Active rental/);
  assert.match(adminHtml, /rpc\('admin_disable_rental_account',\{p_account_id:accountId\}\)/);
  assert.match(adminHtml, /window\.confirm\(`Delete rental ID #\$\{accountId\}/);
});

test('rental account listing and removal RPCs are admin-only and retain order history', () => {
  for (const name of ['admin_list_rental_accounts', 'admin_disable_rental_account']) {
    const body = migration.slice(migration.indexOf(`function public.${name}`));
    assert.match(body, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
  }
  assert.match(migration, /revoke all on function public\.admin_list_rental_accounts\(\) from public, anon;/);
  assert.match(migration, /grant execute on function public\.admin_list_rental_accounts\(\) to authenticated;/);
  assert.match(migration, /revoke all on function public\.admin_disable_rental_account\(bigint\) from public, anon;/);
  assert.match(migration, /grant execute on function public\.admin_disable_rental_account\(bigint\) to authenticated;/);
  assert.match(migration, /where a\.is_enabled\s+order by a\.rental_product_id, a\.id/);
  assert.match(migration, /where a\.id = p_account_id and a\.is_enabled\s+for update/);
  assert.match(migration, /if v_account\.lease_until > clock_timestamp\(\) then/);
  assert.match(migration, /set is_enabled = false/);
  assert.doesNotMatch(migration, /delete from private\.rental_accounts/);
});

test('rental payment can be verified without stock and manually delivered later', () => {
  const paymentReview = availabilityMigration.match(
    /create or replace function public\.admin_review_rental_payment[\s\S]*?\n\$\$;/i
  )?.[0];
  const manualDelivery = availabilityMigration.match(
    /create or replace function public\.admin_manual_assign_rental_key[\s\S]*?\n\$\$;/i
  )?.[0];
  assert.ok(paymentReview);
  assert.ok(manualDelivery);
  assert.match(paymentReview, /if not found then[\s\S]*?payment_status = 'paid'[\s\S]*?'status', 'manual_delivery_required'/);
  assert.match(manualDelivery, /o\.payment_status = 'paid' and o\.utr_number is not null/);
  assert.match(manualDelivery, /extensions\.pgp_sym_encrypt\(v_key_name, v_encryption_key/);
  assert.match(manualDelivery, /lease_order_id, lease_until/);
  assert.match(manualDelivery, /status = 'completed', payment_status = 'paid'/);
  assert.match(manualDelivery, /interval '1 day'/);
  assert.match(availabilityMigration, /payment_status text\s*\)/);
  assert.match(adminHtml, /manualDelivery=item\.status==='new'&&item\.payment_status==='paid'/);
  assert.match(adminHtml, /data-rental-manual-deliver=/);
  assert.match(adminHtml, /admin_manual_assign_rental_key/);
  assert.match(availabilityMigration, /grant execute on function public\.admin_manual_assign_rental_key\(bigint, text\) to authenticated/);
});

test('rental account counts move between available and rented as one-day leases change', () => {
  const paymentReview = availabilityMigration.match(
    /create or replace function public\.admin_review_rental_payment[\s\S]*?\n\$\$;/i
  )?.[0];
  const manualDelivery = availabilityMigration.match(
    /create or replace function public\.admin_manual_assign_rental_key[\s\S]*?\n\$\$;/i
  )?.[0];
  const availableFilter = /count\(a\.id\) filter\(where a\.is_enabled and \(a\.lease_until is null or a\.lease_until <= statement_timestamp\(\)\)\)/;
  const activeFilter = /count\(a\.id\) filter\(where a\.is_enabled and a\.lease_until > statement_timestamp\(\)\)/;
  assert.ok(paymentReview);
  assert.ok(manualDelivery);
  assert.match(countMigration, availableFilter);
  assert.match(countMigration, activeFilter);
  assert.match(paymentReview, /lease_until = clock_timestamp\(\) \+ interval '1 day'/);
  assert.match(manualDelivery, /lease_order_id, lease_until/);
  assert.match(manualDelivery, /v_order\.id, v_expires_at/);
});

test('rental inventory accepts key names only and customer delivery omits legacy passwords', () => {
  assert.match(adminHtml, /id="rental-account-key-name" type="text"/);
  assert.doesNotMatch(adminHtml, /id="rental-account-(?:username|password)"/);
  assert.doesNotMatch(adminHtml, /Rental password|username<TAB>password/);
  assert.match(adminHtml, /const keyName=\$\('rental-account-key-name'\)\.value\.trim\(\)/);
  assert.match(adminHtml, /if\(keyName\)accounts\.push\(keyName\)/);
  assert.match(adminHtml, /for\(const rawLine of bulkLines\)accounts\.push\(rawLine\.trim\(\)\)/);
  assert.match(adminHtml, /rpc\('admin_add_rental_accounts',\{p_product_id:productId,p_accounts:accounts\}\)/);
  assert.match(adminHtml, /rental-account-key-name'\)\.value=''/);
  assert.match(adminHtml, /await renderRentalAdminData\(\)/);

  assert.match(homepage, /function rentalKeyName\(accessDetails\)/);
  assert.match(homepage, /rentalKeyName\(item\.access_details\)/);
  assert.match(homepage, /RENTAL KEY NAME -/);
  const keyNameFunction = homepage.match(/function rentalKeyName\(accessDetails\)\{[\s\S]*?\n    \}/)?.[0];
  assert.ok(keyNameFunction);
  const browserContext = vm.createContext({});
  vm.runInContext(`${keyNameFunction};globalThis.rentalKeyName=rentalKeyName;`, browserContext);
  assert.equal(browserContext.rentalKeyName('RANGER-KEY'), 'RANGER-KEY');
  assert.equal(browserContext.rentalKeyName('Username: RANGER-KEY\nPassword: private-value'), 'RANGER-KEY');
  const guestEmail = guestOrderEmail.deliveryEmail({
    order_id: 7,
    guest_email: 'customer@example.com',
    product_name: 'RANGER',
    rental_access: 'Username: RANGER-KEY\nPassword: private-value'
  });
  assert.match(guestEmail.text, /Rental key name: RANGER-KEY/);
  assert.doesNotMatch(guestEmail.text, /private-value|Password:/);
});

test('rental products support rate edits, stock toggles, and history-preserving removal', () => {
  assert.match(adminHtml, /id="rental-account-product"/);
  assert.match(adminHtml, /id="rental-account-key-name"/);
  assert.match(adminHtml, /one key name per line/);
  assert.match(adminHtml, /const bulkLines=\$\('rental-accounts'\)\.value\.split\(\/\\r\?\\n\/\)/);
  assert.match(adminHtml, /await renderRentalAdminData\(\)/);
  assert.match(adminHtml, /data-edit-rental-product="\$\{item\.product_id\}">Edit rate/);
  assert.match(adminHtml, /data-delete-rental-product="\$\{item\.product_id\}">Delete software/);
  assert.match(adminHtml, /rpc\('admin_disable_rental_product',\{p_product_id:productId\}\)/);
  assert.match(adminHtml, /function editRentalProduct\(button\)/);
  assert.match(adminHtml, /rental-product-submit'\)\.textContent='Update rental rate'/);
  assert.match(productControlsMigration, /where r\.is_enabled/);
  const disableFunction = productControlsMigration.match(/create or replace function public\.admin_disable_rental_product[\s\S]*?\n\$\$;/i)?.[0];
  assert.ok(disableFunction);
  assert.match(disableFunction, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
  assert.match(disableFunction, /set is_enabled = false/);
  assert.doesNotMatch(disableFunction, /delete from|update private\.rental_accounts/i);
  assert.match(productControlsMigration, /revoke all on function public\.admin_disable_rental_product\(bigint\) from public, anon;/);
  assert.match(productControlsMigration, /grant execute on function public\.admin_disable_rental_product\(bigint\) to authenticated;/);
});
