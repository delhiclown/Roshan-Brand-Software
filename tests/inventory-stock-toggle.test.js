const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const adminHtml = fs.readFileSync(path.join(root, 'public', 'admin.html'), 'utf8');
const homepage = fs.readFileSync(path.join(root, 'public', 'index.html'), 'utf8');
const migration = fs.readFileSync(path.join(root, 'supabase', 'inventory-stock-toggle-migration.sql'), 'utf8');
const rentalMigration = fs.readFileSync(path.join(root, 'supabase', 'demo-keys-migration.sql'), 'utf8');
const rentalAvailabilityMigration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203142800_rental_stock_flag_availability.sql'),
  'utf8'
);
const rentalCountMigration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203150000_rental_stock_count_display.sql'),
  'utf8'
);
const scratchRoot = path.join(root, 'supabase', 'scratch-run');

test('admin inventory cards expose independent stock toggles without replacing Hide/Show', () => {
  assert.match(adminHtml, /data-stock-toggle data-stock="\$\{product\.id\}"/);
  assert.match(adminHtml, /data-stock-toggle data-used-key-stock="\$\{item\.id\}"/);
  assert.match(adminHtml, /data-stock-toggle data-demo-stock="\$\{item\.product_id\}"/);
  assert.match(adminHtml, /data-stock-toggle data-stock="\$\{item\.product_id\}"/);
  assert.match(adminHtml, /const rentalAvailable=inStock/);
  assert.match(adminHtml, /rentalAvailable\?'IN STOCK':'OUT OF STOCK'/);
  assert.doesNotMatch(adminHtml, /Pehle rental ID add karein/);
  assert.doesNotMatch(adminHtml, /canMarkInStock|stockButtonLabel/);
  assert.match(adminHtml, /finally\{if\(button\.isConnected\)button\.disabled=false\}/);
  assert.match(adminHtml, /accountProductSelect\.innerHTML=state\.rentalProducts\.length/);
  assert.match(adminHtml, /button\.textContent='Adding rental key names…'/);
  assert.match(adminHtml, /Rental key names were saved for \$\{softwareName\}, but its inventory count did not increase/);
  assert.match(adminHtml, /data-toggle-used-key="\$\{item\.id\}"/);
  assert.match(adminHtml, /Mark out of stock/);
  assert.match(adminHtml, /Mark in stock/);
  assert.match(adminHtml, /Saving stock…/);
  assert.match(adminHtml, /Stock updated\./);
  assert.match(adminHtml, /setProductStock\(button\.dataset\.stock,button\.dataset\.nextStock,button\)\.catch/);
  assert.match(adminHtml, /setInventoryStock\([^)]*admin_set_used_key_stock/);
  assert.match(adminHtml, /setInventoryStock\([^)]*admin_set_demo_key_stock/);
  assert.match(adminHtml, /rpc\('admin_set_product_stock'/);
  assert.match(adminHtml, /button\.disabled=true/);
});

test('rental availability is controlled only by product stock flag', () => {
  const adminList = rentalAvailabilityMigration.match(/create or replace function public\.admin_list_rental_products\(\)[\s\S]*?\n\$\$;/i)?.[0];
  const publicList = rentalAvailabilityMigration.match(/create or replace function public\.list_available_rental_products\(\)[\s\S]*?\n\$\$;/i)?.[0];
  const setStock = rentalAvailabilityMigration.match(/create or replace function public\.admin_set_product_stock[\s\S]*?\n\$\$;/i)?.[0];
  const createRental = rentalAvailabilityMigration.match(/create or replace function public\.create_rental_order[\s\S]*?\n\$\$;/i)?.[0];
  const guestCreate = rentalAvailabilityMigration.match(/create or replace function public\.guest_create_order[\s\S]*?\n\$\$;/i)?.[0];
  const addAccounts = rentalMigration.match(/create or replace function public\.admin_add_rental_accounts[\s\S]*?\n\$\$;/i)?.[0];
  assert.ok(adminList);
  assert.ok(publicList);
  assert.ok(setStock);
  assert.ok(createRental);
  assert.ok(guestCreate);
  assert.ok(addAccounts);
  assert.match(adminList, /count\(a\.id\) filter\(where a\.is_enabled and \(a\.lease_until is null or a\.lease_until <= clock_timestamp\(\)\)\)/);
  assert.match(adminList, /count\(a\.id\) filter\(where a\.is_enabled and a\.lease_until > clock_timestamp\(\)\)/);
  assert.match(adminList, /p\.in_stock and \(p\.stock_status is null or p\.stock_status = 'available'\)/);
  assert.doesNotMatch(publicList, /having count\(a\.id\)/);
  assert.match(publicList, /p\.in_stock and \(p\.stock_status is null or p\.stock_status = 'available'\)/);
  assert.match(setStock, /set in_stock = v_in_stock, stock_status = p_stock_status/);
  assert.doesNotMatch(setStock, /rental_accounts|available_count/);
  assert.doesNotMatch(createRental, /rental_accounts|No rental IDs are currently available/);
  assert.doesNotMatch(guestCreate, /No rental IDs are currently available|private\.rental_accounts/);
  assert.match(addAccounts, /extensions\.pgp_sym_encrypt\(v_account, v_encryption_key/);
  assert.match(addAccounts, /length\(v_account\) not between 1 and 4000/);
  assert.doesNotMatch(addAccounts, /Username:|Password:|p_username|p_password/);
  assert.match(rentalMigration, /grant execute on function public\.admin_add_rental_accounts\(bigint, text\[\]\) to authenticated/);
  assert.match(homepage, /const canRent=inStock/);
  assert.match(rentalAvailabilityMigration, /o\.payment_status = 'pending'/);
  assert.match(rentalAvailabilityMigration, /'status', 'manual_delivery_required'/);
  assert.match(rentalAvailabilityMigration, /public\.admin_manual_assign_rental_key/);
  assert.match(rentalAvailabilityMigration, /notify pgrst, 'reload schema'/);
});

test('admin and customer rental counts share enabled, available, and active account totals', () => {
  const adminList = rentalCountMigration.match(/create or replace function public\.admin_list_rental_products\(\)[\s\S]*?\n\$\$;/i)?.[0];
  const publicList = rentalCountMigration.match(/create function public\.list_available_rental_products\(\)[\s\S]*?\n\$\$;/i)?.[0];
  const availableCount = /count\(a\.id\) filter\(where a\.is_enabled and \(a\.lease_until is null or a\.lease_until <= statement_timestamp\(\)\)\)/;
  const activeCount = /count\(a\.id\) filter\(where a\.is_enabled and a\.lease_until > statement_timestamp\(\)\)/;
  assert.ok(adminList);
  assert.ok(publicList);
  for (const list of [adminList, publicList]) {
    assert.match(list, availableCount);
    assert.match(list, activeCount);
    assert.match(list, /left join private\.rental_accounts as a on a\.rental_product_id = r\.product_id/);
  }
  assert.match(publicList, /available_count bigint, active_count bigint, in_stock boolean/);
  assert.match(rentalCountMigration, /drop function if exists public\.list_available_rental_products\(\)/);
  assert.match(rentalCountMigration, /grant execute on function public\.list_available_rental_products\(\) to anon, authenticated/);
  assert.match(rentalCountMigration, /notify pgrst, 'reload schema'/);
});

test('rental count labels hide available IDs while out of stock and show zero-key manual delivery', () => {
  const adminLabel = adminHtml.match(/function rentalInventoryCountLabel\(item\)\{[\s\S]*?\n    \}/)?.[0];
  const customerLabel = homepage.match(/function rentalAvailabilityLabel\(item\)\{[\s\S]*?\n    \}/)?.[0];
  const noKeysHelper = homepage.match(/function rentalHasNoKeys\(item\)\{[\s\S]*?\n    \}/)?.[0];
  assert.ok(adminLabel);
  assert.ok(customerLabel);
  assert.ok(noKeysHelper);
  const context = vm.createContext({});
  vm.runInContext(`${adminLabel};${customerLabel};${noKeysHelper};globalThis.adminLabel=rentalInventoryCountLabel;globalThis.customerLabel=rentalAvailabilityLabel;globalThis.noKeys=rentalHasNoKeys;`, context);
  const stocked = {in_stock: true, available_count: 4, active_count: 2};
  const empty = {in_stock: true, available_count: 0, active_count: 0};
  const outOfStock = {in_stock: false, available_count: 4, active_count: 2};
  assert.equal(context.adminLabel(stocked), '4 available · 2 rented');
  assert.equal(context.adminLabel(outOfStock), 'Out of stock · 2 rented');
  assert.equal(context.customerLabel(stocked), '4 available · 2 rented');
  assert.equal(context.customerLabel(outOfStock), 'Out of stock');
  assert.equal(context.noKeys(empty), true);
  assert.equal(context.noKeys(outOfStock), false);
  assert.match(adminHtml, /countLabel\.textContent=rentalInventoryCountLabel/);
  assert.match(adminHtml, /data-available-count="\$\{availableCount\}"/);
  assert.match(adminHtml, /if\(card\?\.closest\('#rental-inventory-list'\)\)\{[\s\S]*?await renderRentalAdminData\(\)/);
  assert.match(homepage, /const canRent=inStock/);
  assert.match(homepage, /0 keys added/);
  assert.match(homepage, /const availabilityLabel=rentalAvailabilityLabel\(item\)/);
  assert.match(homepage, /const noKeysNote=rentalHasNoKeys\(item\)/);
});

test('customers see out-of-stock used, demo, rental, and regular products with purchase actions disabled', () => {
  assert.match(homepage, /in_stock:product\.in_stock!==false&&\(product\.stock_status==null\|\|product\.stock_status==='available'\)/);
  assert.match(homepage, /data-claim-demo=.*?\$\{available\?'':'disabled'\}/);
  assert.match(homepage, /data-rent-product=.*?\$\{canRent\?'':'disabled'\}/);
  assert.match(homepage, /data-buy-used-key=.*?\$\{canBuy\?'':'disabled'\}/);
  assert.match(homepage, /Out of stock/);
  assert.match(homepage, /state\.usedKeys\.filter\(item=>item\.in_stock!==false&&Number\(item\.remaining_days\)>0\)/);
});

test('new key stock fields default in stock and admin RPCs enforce database authorization', () => {
  assert.match(migration, /alter table private\.used_key_inventory\s+add column if not exists in_stock boolean not null default true/i);
  assert.match(migration, /alter table private\.demo_key_inventory\s+add column if not exists in_stock boolean not null default true/i);
  for (const fn of ['admin_set_used_key_stock', 'admin_set_demo_key_stock', 'admin_set_product_stock']) {
    const body = migration.slice(migration.indexOf(`function public.${fn}`));
    assert.match(body, /if not public\.is_store_admin\(\) then raise exception 'Admin access required'; end if;/);
    assert.match(body, /revoke all on function public\./);
    assert.match(body, /grant execute on function public\./);
  }
  assert.match(migration, /where k\.id = p_id and k\.status in \('available', 'hidden', 'reserved'\)/);
  assert.match(migration, /where i\.product_id = p_product_id/);
  assert.match(migration, /create or replace function public\.admin_set_product_stock\(/);
  assert.match(migration, /set in_stock = v_in_stock, stock_status = p_stock_status/);
});

test('customer availability and checkout UTR submission recheck current stock in SQL', () => {
  assert.match(migration, /i\.in_stock and p\.in_stock/);
  assert.match(migration, /i\.in_stock\s+and\s+p\.in_stock\s+and\s+\(p\.stock_status is null or p\.stock_status = 'available'\)/);
  assert.match(migration, /k\.in_stock and k\.expiry_at > clock_timestamp\(\)/);
  assert.match(migration, /create or replace function private\.guard_order_stock_on_utr\(\)/);
  assert.match(migration, /before update of utr, utr_number on public\.orders/);
  assert.match(migration, /This Used Key is out of stock\. Choose another key\./);
  assert.match(migration, /This product is out of stock\. Please choose another product\./);
  assert.match(migration, /This rental is out of stock\. Please choose another option\./);
  assert.match(migration, /for share/);
});

test('changed RPC return shapes are dropped and re-granted before recreation', () => {
  const changedFunctions = [
    'admin_list_used_keys',
    'list_available_used_keys',
    'admin_list_demo_keys',
    'list_available_demo_keys',
    'admin_list_rental_products',
    'list_available_rental_products'
  ];
  for (const name of changedFunctions) {
    const drop = migration.indexOf(`drop function if exists public.${name}();`);
    const create = migration.indexOf(`create function public.${name}()`, drop);
    assert.ok(drop >= 0 && create > drop, `${name} must be dropped before changing its return columns`);
    assert.ok(migration.indexOf(`grant execute on function public.${name}()`) > create, `${name} must be re-granted`);
  }
});

test('scratch-run assemblies and split parts include the current stock migration', () => {
  const normalize = value => value.replace(/\r\n/g, '\n').trim();
  const source = normalize(migration);
  for (const route of ['route-A-monolithic.sql', 'route-B-split.sql']) {
    assert.ok(normalize(fs.readFileSync(path.join(scratchRoot, route), 'utf8')).includes(source), `${route} is not synchronized`);
  }
  for (const part of [
    path.join('parts-route-A', '17-inventory-stock-toggle-migration.sql'),
    path.join('parts-route-B', '20-inventory-stock-toggle-migration.sql')
  ]) {
    assert.ok(normalize(fs.readFileSync(path.join(scratchRoot, part), 'utf8')).includes(source), `${part} is not synchronized`);
  }
});
