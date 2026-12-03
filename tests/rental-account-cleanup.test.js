const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const adminHtml = fs.readFileSync(path.join(root, 'public', 'admin.html'), 'utf8');
const migration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203123800_admin_delete_expired_rental_accounts.sql'),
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
