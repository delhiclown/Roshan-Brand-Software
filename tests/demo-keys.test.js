const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const homepage = fs.readFileSync(path.join(root, 'public', 'index.html'), 'utf8');
const adminHtml = fs.readFileSync(path.join(root, 'public', 'admin.html'), 'utf8');
const migration = fs.readFileSync(path.join(root, 'supabase', 'demo-keys-migration.sql'), 'utf8');
const customDemoMigration = fs.readFileSync(path.join(root, 'supabase', 'demo-custom-software-migration.sql'), 'utf8');
const accessMigration = fs.readFileSync(path.join(root, 'supabase', 'migrations', '20261203132000_demo_panel_access_unlimited_claims.sql'), 'utf8');
const guestCheckoutApi = fs.readFileSync(path.join(root, 'api', 'guest-checkout.js'), 'utf8');
const notifyOrder = fs.readFileSync(path.join(root, 'api', 'notify-order.js'), 'utf8');

test('customers can claim a Google Gmail demo and view it with the software download in My Orders', () => {
  assert.match(homepage, /id="demo-keys-view"/);
  assert.match(homepage, /data-claim-demo=/);
  assert.match(homepage, /Free Demo Key/);
  assert.match(homepage, /data-buy-demo-product=/);
  assert.match(homepage, /Paid key kharido/);
  assert.match(homepage, /rpc\('claim_demo_key'/);
  assert.match(homepage, /rpc\('my_demo_keys'\)/);
  assert.match(homepage, /data-demo-claim-status role="status" aria-live="polite"/);
  assert.match(homepage, /Your demo key is ready/);
  assert.match(homepage, /typeof data\.license_key!=='string'/);
  assert.match(homepage, /Panel username:/);
  assert.match(homepage, /Panel password:/);
  assert.match(homepage, /target="_blank" rel="noopener noreferrer">Download \$\{escapeHtml\(data\.software_name/);
  assert.match(homepage, /download_link:item\.download_link/);
  assert.match(homepage, /demo_validity_days:item\.validity_days/);
});

test('demo claim click opens sign-in or resumes the guest demo flow with visible errors', () => {
  assert.match(homepage, /sessionStorage\.setItem\('pending-demo-product',String\(productId\)\)/);
  assert.match(homepage, /openAuthPage\('signin','demo'\)/);
  assert.match(homepage, /if\(intent==='demo'\)\$\('auth-subtitle'\)\.textContent=.*Gmail account to claim this demo/);
  assert.match(homepage, /const pendingDemoProductId=resumeDemo\?sessionStorage\.getItem\('pending-demo-product'\):''/);
  assert.match(homepage, /if\(pendingDemoProductId\)\{[\s\S]*?openGuestCheckout\('demo',demo\)/);
  assert.match(homepage, /void claimDemoKey\(claimButton\.dataset\.claimDemo,claimButton\)\.catch/);
});

test('rental flow uses exact server amount, UTR verification and admin-only account assignment', () => {
  assert.match(homepage, /id="rental-software-view"/);
  assert.match(homepage, /collectionRpc\('list_available_rental_products'\)/);
  assert.match(homepage, /const canRent=inStock;/);
  assert.doesNotMatch(homepage, /const canRent=inStock&&available>0/);
  assert.match(homepage, /0 keys added/);
  assert.match(homepage, /const resumeRental=state\.authIntent==='rental'/);
  assert.match(homepage, /const pendingRentalProductId=resumeRental\?sessionStorage\.getItem\('pending-rental-product'\):''/);
  assert.match(homepage, /if\(pendingRentalProductId\)\{[\s\S]*?openGuestCheckout\('rental'/);
  assert.match(homepage, /prepare_rental_payment_order/);
  assert.match(homepage, /purchase_rental_with_wallet/);
  assert.match(homepage, /checkout\.rental\s*\?state\.client\.rpc\('submit_rental_payment_utr'/);
  assert.match(homepage, /rental payment order has expired\. UTR submission is closed/);
  assert.match(homepage, /rpc\('my_rental_orders'\)/);
  assert.match(homepage, /delivery_text:rentalKeyName\(item\.access_details\)/);
  assert.match(homepage, /submitUpiProductPayment/);
  assert.match(adminHtml, /id="rental-panel"/);
  assert.match(adminHtml, /rpc\('admin_save_rental_product'/);
  assert.match(adminHtml, /rpc\('admin_add_rental_accounts'/);
  assert.match(adminHtml, /rpc\('admin_review_rental_payment'/);
  assert.match(migration, /for update skip locked/);
  assert.match(migration, /lease_until = clock_timestamp\(\) \+ interval '1 day'/);
  assert.match(migration, /extensions\.pgp_sym_encrypt\(v_account, v_encryption_key/);
  assert.match(migration, /extensions\.pgp_sym_decrypt\(a\.account_encrypted, v_encryption_key\)/);
  assert.match(migration, /a\.lease_order_id = o\.id and a\.lease_until > clock_timestamp\(\)/);
  assert.match(migration, /unique index if not exists orders_utr_number_unique_idx|payment_utr_claims/);
  assert.match(migration, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
});

test('admin has a separate demo-key inventory form with custom software and photo upload', () => {
  assert.match(adminHtml, /id="demo-keys-panel"/);
  assert.match(adminHtml, /id="demo-key-product"/);
  assert.match(adminHtml, /<option value="__custom__">Custom<\/option>/);
  assert.match(adminHtml, /id="demo-key-custom-name"/);
  assert.match(adminHtml, /id="demo-key-custom-image" type="file"/);
  assert.match(adminHtml, /id="demo-key-image-preview"/);
  assert.match(adminHtml, /id="demo-key-download-url" type="url"/);
  assert.match(adminHtml, /id="demo-key-value"/);
  assert.match(adminHtml, /id="demo-panel-username"/);
  assert.match(adminHtml, /id="demo-panel-password"/);
  assert.match(adminHtml, /Panel credentials are encrypted when saved and shown to customers after they claim this demo/);
  assert.match(adminHtml, /id="demo-key-days"/);
  assert.match(adminHtml, /rpc\('admin_save_demo_key_with_access'/);
  assert.match(adminHtml, /rpc\('admin_save_custom_demo_key_with_access'/);
  assert.match(adminHtml, /rpc\('admin_list_demo_keys'\)/);
});

test('Demo Keys selector includes existing demo-only Software products', () => {
  const showDemoKeys = adminHtml.match(/async function showDemoKeys\(\)\{[\s\S]*?\n    \}/)?.[0];
  assert.ok(showDemoKeys);
  assert.match(showDemoKeys, /\.from\('products'\)\.select\('id,name'\)\.eq\('category','software'\)\.order\('name'\)/);
  assert.doesNotMatch(showDemoKeys, /\.eq\('demo_only',false\)/);
});

test('custom demo software has its own download link and stays out of the paid storefront', () => {
  assert.match(customDemoMigration, /add column if not exists demo_only boolean not null default false/);
  assert.match(customDemoMigration, /create or replace function public\.admin_save_demo_key_with_link/);
  assert.match(customDemoMigration, /create or replace function public\.admin_save_custom_demo_key/);
  assert.match(customDemoMigration, /p_image_url text default null/);
  assert.match(customDemoMigration, /notify pgrst, 'reload schema';/);
  assert.match(adminHtml, /p_image_url:imageUrl/);
  assert.match(customDemoMigration, /set image_url = p_image_url/);
  assert.match(homepage, /const USED_KEY_FALLBACK_IMAGE=['"]\/assets\/demo-key-artwork\.png['"]/);
  assert.match(homepage, /safeHttpUrl\(item\.image_url\)\|\|USED_KEY_FALLBACK_IMAGE/);
  assert.match(homepage, /Number\(item\.price\)>0\?`<button class="back"/);
  assert.match(customDemoMigration, /insert into public\.product_download_links/);
  assert.match(customDemoMigration, /'software', btrim\(p_software_name\), 'Demo-only software', 0, 0, true/);
  assert.match(customDemoMigration, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
  assert.match(homepage, /plan_6_pnr_enabled'\)\.eq\('demo_only',false\)/);
});

test('new Software products already support uploaded photos, selling price, and saved download links', () => {
  assert.match(adminHtml, /id="product-image" type="file"/);
  assert.match(adminHtml, /id="price" type="number"/);
  assert.match(adminHtml, /id="download-url" type="url"/);
  assert.match(adminHtml, /uploadProductImage\(file\)/);
  assert.match(adminHtml, /product\.image_url=await uploadProductImage\(file\)/);
  assert.match(adminHtml, /selling_price:sellingPrice/);
  assert.match(adminHtml, /from\('product_download_links'\)\.upsert/);
  assert.match(homepage, /select\('id,category,name,description,image_url,price/);
  assert.match(homepage, /class="product-image" src="\$\{escapeHtml\(imageUrl\)\}"/);
});

test('demo inventory is encrypted, Gmail auth and owner/admin boundaries are enforced server-side', () => {
  assert.match(migration, /license_key_encrypted bytea not null/);
  assert.match(migration, /extensions\.pgp_sym_encrypt/);
  assert.match(migration, /extensions\.pgp_sym_decrypt/);
  assert.match(migration, /unique \(email_normalized, product_id\)/);
  assert.match(migration, /auth\.jwt\(\)->'app_metadata'->>'provider'.*'google'/s);
  assert.match(migration, /v_email_normalized !~ '\^\[\^@\]\+@gmail\[.\]com\$'/);
  assert.match(migration, /where c\.user_id = v_user_id and c\.email_normalized = v_email/);
  assert.match(migration, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
  assert.match(migration, /revoke all on private\.demo_key_inventory, private\.demo_key_claims from anon, authenticated/);
});

test('demo panel credentials stay encrypted, repeat claims are allowed, and credentials are only returned to claimants', () => {
  const claimFunction = accessMigration.match(/create or replace function public\.claim_demo_key[\s\S]*?\n\$\$;/i)?.[0];
  const guestClaimFunction = accessMigration.match(/create or replace function public\.guest_claim_demo_key[\s\S]*?\n\$\$;/i)?.[0];
  const myDemoKeysFunction = accessMigration.match(/create function public\.my_demo_keys[\s\S]*?\n\$\$;/i)?.[0];
  assert.ok(claimFunction);
  assert.ok(guestClaimFunction);
  assert.ok(myDemoKeysFunction);
  assert.match(accessMigration, /add column if not exists panel_username_encrypted bytea/);
  assert.match(accessMigration, /add column if not exists panel_password_encrypted bytea/);
  assert.match(accessMigration, /pgp_sym_encrypt\(btrim\(p_panel_username\), v_encryption_key/);
  assert.match(accessMigration, /pgp_sym_encrypt\(p_panel_password, v_encryption_key/);
  assert.match(accessMigration, /drop constraint if exists demo_key_claims_email_product_unique/);
  assert.match(claimFunction, /on conflict \(user_id, product_id\) do update/);
  assert.doesNotMatch(claimFunction, /already claimed this software demo/i);
  assert.doesNotMatch(guestClaimFunction, /unique_violation|per email, device, and IP/i);
  assert.match(claimFunction, /'panel_username', v_panel_username/);
  assert.match(claimFunction, /'panel_password', v_panel_password/);
  assert.match(claimFunction, /if v_panel_username is null or v_panel_password is null then[\s\S]*?This demo panel login is not configured yet/);
  assert.match(guestClaimFunction, /'panel_username', v_panel_username/);
  assert.match(guestClaimFunction, /'panel_password', v_panel_password/);
  assert.match(guestClaimFunction, /if v_panel_username is null or v_panel_password is null then[\s\S]*?This demo panel login is not configured yet/);
  assert.match(myDemoKeysFunction, /where c\.user_id = v_user_id/);
  assert.match(accessMigration, /revoke all on function public\.guest_claim_demo_key[\s\S]*?from public, anon, authenticated/);
  assert.match(accessMigration, /grant execute on function public\.guest_claim_demo_key[\s\S]*?to service_role/);
  assert.match(homepage, /function renderDemoPanelCredentials\(username,password\)/);
  assert.match(homepage, /order\.is_demo_key\?renderDemoPanelCredentials\(order\.panel_username,order\.panel_password\)/);
  const demoEmailFunction = guestCheckoutApi.match(/function demoKeyEmail\(data\)[\s\S]*?\n\}/)?.[0];
  assert.ok(demoEmailFunction);
  assert.doesNotMatch(demoEmailFunction, /panel_(username|password)/);
});

test('all Demo and Rental admin RPCs enforce database admin authorization and private delivery ownership', () => {
  const adminFunctions = [...migration.matchAll(/create or replace function public\.admin_[a-z0-9_]+\s*\([\s\S]*?\n\$\$;/gi)];
  assert.equal(adminFunctions.length, 7);
  for (const [functionSql] of adminFunctions) {
    assert.match(functionSql, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
  }
  assert.match(migration, /where c\.user_id = v_user_id and c\.email_normalized = v_email/);
  assert.match(migration, /where o\.user_id = v_user_id and o\.product_type = 'rental'/);
  assert.match(homepage, /filter\(order=>order\.product_type!=='rental'\)/);
  assert.match(migration, /auth\.uid\(\)/);
  assert.match(notifyOrder, /'rental'\]\.includes\(order\.product_type\)/);
  assert.match(notifyOrder, /order\.product_type === 'rental'[\s\S]*?'RENTAL SOFTWARE · 1 DAY'/);
});

test('homepage and admin inline scripts parse after Demo Keys changes', () => {
  for (const [file, html] of [['public/index.html', homepage], ['public/admin.html', adminHtml]]) {
    const scripts = [...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)]
      .map(match => match[1])
      .filter(script => script.trim());
    assert.ok(scripts.length > 0, `${file} should contain inline scripts`);
    scripts.forEach((script, index) => {
      assert.doesNotThrow(() => new vm.Script(script, { filename: `${file} inline script ${index + 1}` }));
    });
  }
});
