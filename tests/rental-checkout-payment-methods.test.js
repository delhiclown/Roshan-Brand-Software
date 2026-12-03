const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const homepage = fs.readFileSync(path.join(root, 'public', 'index.html'), 'utf8');
const adminHtml = fs.readFileSync(path.join(root, 'public', 'admin.html'), 'utf8');
const migration = fs.readFileSync(
  path.join(root, 'supabase', 'migrations', '20261203154000_rental_checkout_payment_methods.sql'),
  'utf8'
);

test('rental uses the shared checkout tabs, UPI details, QR, and UTR form', () => {
  assert.match(homepage, /state\.checkout=\{\s*rental:true/);
  assert.match(homepage, /renderCheckout\(\);\s*\}/);
  assert.match(homepage, /methodLabels=\{wallet:'Pay from Wallet',upi_qr:'Scan QR \(UPI\)',upi_app:'UPI ID \/ App'\}/);
  assert.match(homepage, /Scan with a UPI app and pay exactly ₹\$\{money\(pricing\.finalPrice\)\}/);
  assert.match(homepage, /Enter the 12-digit UTR \/ transaction ID to submit your order for verification\./);
  assert.match(homepage, /Submit UTR for review/);
  assert.match(homepage, /data-upi-scheme="\$\{scheme\}"/);
  assert.match(homepage, /copy-checkout-upi/);
  assert.doesNotMatch(homepage, /id="rental-payment-qr"|async function submitRentalPayment/);
});

test('rental UPI orders use the shared countdown and expire without accepting a late UTR', () => {
  assert.match(homepage, /paymentTimerMarkup\(checkout\)/);
  assert.match(homepage, /Time left to submit UTR/);
  assert.match(homepage, /expire_my_payment_order/);
  assert.match(homepage, /!rentalOrderExpired/);
  assert.match(migration, /v_expires_at := v_now \+ interval '10 minutes'/);
  assert.match(migration, /o\.payment_expires_at > clock_timestamp\(\)/);
  assert.match(migration, /prepare_rental_payment_order/);
  assert.match(migration, /notify pgrst, 'reload schema'/);
});

test('rental wallet payment is atomic and manual delivery remains available without rental keys', () => {
  assert.match(homepage, /purchase_rental_with_wallet/);
  assert.match(homepage, /p_product_id:Number\(checkout\.rentalProductId\),p_expected_price:price/);
  assert.match(migration, /p_expected_price numeric/);
  assert.match(migration, /pg_advisory_xact_lock\(hashtextextended\(v_user_id::text, 0\)\)/);
  assert.match(migration, /update public\.wallets as w set balance = w\.balance - v_rental\.daily_rate/);
  assert.match(migration, /insert into public\.wallet_transactions \(user_id, type, amount, note, order_id\)/);
  assert.match(migration, /o\.payment_method = 'wallet' and o\.rental_account_id is null/);
  assert.match(adminHtml, /admin_manual_assign_rental_key/);
  assert.match(migration, /o\.payment_method = 'wallet' or o\.utr_number is not null/);
});
