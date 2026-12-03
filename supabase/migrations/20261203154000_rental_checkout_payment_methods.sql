begin;

create or replace function public.prepare_rental_payment_order(
  p_product_id bigint,
  p_payment_method text,
  p_order_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_rental public.rental_products%rowtype;
  v_order public.orders%rowtype;
  v_now timestamptz := clock_timestamp();
  v_expires_at timestamptz;
  v_grace_minutes integer;
begin
  if v_user_id is null then raise exception 'Sign in required'; end if;
  if p_product_id is null or p_product_id <= 0 then
    return jsonb_build_object('ok', false, 'message', 'Choose a valid rental product.');
  end if;
  if p_payment_method not in ('upi_qr', 'upi_app') then
    return jsonb_build_object('ok', false, 'message', 'Choose a supported UPI payment method.');
  end if;
  if not coalesce((
    select case p_payment_method
      when 'upi_qr' then s.enable_upi_qr
      when 'upi_app' then s.enable_upi_app
      else false
    end and length(trim(coalesce(s.upi_id, ''))) > 0
      and length(trim(coalesce(s.upi_payee_name, ''))) > 0
    from public.settings as s where s.id = true
  ), false) then
    return jsonb_build_object('ok', false, 'message', 'This UPI payment method is currently unavailable.');
  end if;

  select r.* into v_rental
  from public.rental_products as r
  where r.product_id = p_product_id and r.is_enabled
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This rental is no longer available.');
  end if;
  select p.* into v_product
  from public.products as p
  where p.id = p_product_id and lower(p.category) = 'software'
    and p.in_stock and (p.stock_status is null or p.stock_status = 'available')
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This rental is out of stock.');
  end if;

  if p_order_id is not null then
    select o.* into v_order
    from public.orders as o
    where o.id = p_order_id and o.user_id = v_user_id
      and o.product_type = 'rental' and o.rental_product_id = p_product_id
      and o.status in ('unpaid', 'pending_payment') and o.utr is null
      and o.payment_expires_at > v_now
    for update;
    if not found then
      return jsonb_build_object('ok', false, 'message', 'This rental payment order has expired.');
    end if;
    update public.orders as o set payment_method = p_payment_method
    where o.id = v_order.id
    returning o.* into v_order;
  else
    select o.* into v_order
    from public.orders as o
    where o.user_id = v_user_id and o.product_type = 'rental'
      and o.rental_product_id = p_product_id
      and o.payment_method in ('upi_qr', 'upi_app')
      and o.status in ('unpaid', 'pending_payment') and o.utr is null
      and o.payment_expires_at > v_now
    order by o.created_at desc
    limit 1
    for update;
    if found then
      update public.orders as o set payment_method = p_payment_method
      where o.id = v_order.id
      returning o.* into v_order;
    else
      v_expires_at := v_now + interval '10 minutes';
      insert into public.orders (
        user_id, product_id, product_name, product_type, price, amount, status,
        payment_method, payment_status, quantity, coupon_code, discount_percent,
        original_price, rental_product_id, payment_expires_at
      ) values (
        v_user_id, v_product.id, v_product.name, 'rental', v_rental.daily_rate,
        v_rental.daily_rate, 'unpaid', p_payment_method, 'pending', 1,
        null, 0, v_rental.daily_rate, v_rental.product_id, v_expires_at
      ) returning * into v_order;
    end if;
  end if;

  select coalesce(c.payment_grace_minutes, 5) into v_grace_minutes
  from public.payment_timer_config as c where c.id = true;
  return jsonb_build_object(
    'ok', true, 'order_id', v_order.id, 'product_id', v_order.product_id,
    'product_name', v_order.product_name, 'price', v_order.price,
    'original_price', v_order.original_price, 'payment_method', v_order.payment_method,
    'status', v_order.status, 'payment_expires_at', v_order.payment_expires_at,
    'server_now', clock_timestamp(), 'grace_minutes', coalesce(v_grace_minutes, 5)
  );
end;
$$;

create or replace function public.submit_rental_payment_utr(p_order_id bigint, p_utr text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_utr text := btrim(coalesce(p_utr, ''));
  v_order public.orders%rowtype;
  v_attempts integer;
begin
  if v_user_id is null then raise exception 'Sign in required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 0));
  select count(*) into v_attempts from private.order_utr_attempts as a
    where a.user_id = v_user_id and a.attempted_at > clock_timestamp() - interval '1 hour';
  if v_attempts >= 5 then
    return jsonb_build_object('ok', false, 'message', 'Too many UTR attempts. Try again in an hour.');
  end if;
  insert into private.order_utr_attempts (user_id) values (v_user_id);
  if v_utr !~ '^[0-9]{12}$' then
    return jsonb_build_object('ok', false, 'message', 'Enter a valid 12-digit UTR / transaction ID.');
  end if;
  select o.* into v_order from public.orders as o
    where o.id = p_order_id and o.user_id = v_user_id
      and o.product_type = 'rental' and o.rental_product_id is not null
      and o.payment_method in ('upi_qr', 'upi_app')
      and o.status in ('unpaid', 'pending_payment') and o.utr is null
      and o.payment_expires_at > clock_timestamp()
    for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This rental payment order has expired or can no longer accept a UTR.');
  end if;
  if exists(select 1 from public.payment_utr_claims as c where c.utr_normalized = v_utr)
     or exists(select 1 from public.topup_requests as t where lower(t.utr) = lower(v_utr))
     or exists(select 1 from public.orders as o where o.utr_number = v_utr) then
    return jsonb_build_object('ok', false, 'message', 'This UTR has already been submitted.');
  end if;
  insert into public.payment_utr_claims (utr_normalized, source)
    values (v_utr, 'product_order') on conflict do nothing;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This UTR has already been submitted.');
  end if;
  update public.orders as o set
    utr = v_utr, utr_number = v_utr, utr_submitted_at = clock_timestamp(),
    payment_submitted_at = clock_timestamp(), status = 'new', payment_status = 'pending'
  where o.id = v_order.id;
  return jsonb_build_object('ok', true, 'order_id', v_order.id, 'status', 'new');
end;
$$;

create or replace function public.purchase_rental_with_wallet(
  p_product_id bigint,
  p_expected_price numeric
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_rental public.rental_products%rowtype;
  v_account private.rental_accounts%rowtype;
  v_order_id bigint;
  v_balance numeric(12, 2);
  v_expires_at timestamptz;
  v_has_account boolean := false;
  v_pending_order public.orders%rowtype;
begin
  if v_user_id is null then raise exception 'Sign in required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 0));
  if not coalesce((select s.enable_wallet_payments from public.settings as s where s.id = true), false) then
    return jsonb_build_object('ok', false, 'reason', 'payment_disabled', 'message', 'Wallet payments are currently unavailable.');
  end if;
  select r.* into v_rental from public.rental_products as r
    where r.product_id = p_product_id and r.is_enabled for share;
  if not found then return jsonb_build_object('ok', false, 'message', 'This rental is unavailable.'); end if;
  select p.* into v_product from public.products as p
    where p.id = p_product_id and lower(p.category) = 'software'
      and p.in_stock and (p.stock_status is null or p.stock_status = 'available')
    for share;
  if not found then return jsonb_build_object('ok', false, 'message', 'This rental is out of stock.'); end if;
  if p_expected_price is distinct from v_rental.daily_rate then
    return jsonb_build_object('ok', false, 'reason', 'price_changed', 'price', v_rental.daily_rate);
  end if;

  select o.* into v_pending_order from public.orders as o
    where o.user_id = v_user_id and o.product_type = 'rental'
      and o.rental_product_id = v_rental.product_id
      and o.status = 'new' and o.payment_status = 'pending' and o.utr is not null
    order by o.created_at desc limit 1 for update;
  if found then
    return jsonb_build_object('ok', false, 'message', 'A rental UTR is already awaiting verification.');
  end if;
  insert into public.wallets (user_id) values (v_user_id) on conflict (user_id) do nothing;
  select w.balance into v_balance from public.wallets as w where w.user_id = v_user_id for update;
  if v_balance < v_rental.daily_rate then
    return jsonb_build_object('ok', false, 'reason', 'insufficient_balance', 'balance', v_balance);
  end if;
  update public.orders as o set status = 'expired', payment_status = 'rejected'
    where o.user_id = v_user_id and o.product_type = 'rental'
      and o.rental_product_id = v_rental.product_id
      and o.payment_method in ('upi_qr', 'upi_app')
      and o.status in ('unpaid', 'pending_payment') and o.utr is null;

  select a.* into v_account from private.rental_accounts as a
    where a.rental_product_id = v_rental.product_id and a.is_enabled
      and (a.lease_until is null or a.lease_until <= clock_timestamp())
    order by a.id for update skip locked limit 1;
  v_has_account := found;
  v_expires_at := case when v_has_account then clock_timestamp() + interval '1 day' else null end;

  update public.wallets as w set balance = w.balance - v_rental.daily_rate, updated_at = clock_timestamp()
    where w.user_id = v_user_id returning w.balance into v_balance;
  insert into public.orders (
    user_id, product_id, product_name, product_type, price, amount, status,
    payment_method, payment_status, quantity, original_price, rental_product_id,
    rental_account_id, rental_expires_at, completed_at, delivered_at
  ) values (
    v_user_id, v_product.id, v_product.name, 'rental', v_rental.daily_rate,
    v_rental.daily_rate, case when v_has_account then 'completed' else 'new' end,
    'wallet', 'paid', 1, v_rental.daily_rate, v_rental.product_id,
    case when v_has_account then v_account.id else null end,
    v_expires_at, case when v_has_account then clock_timestamp() else null end,
    case when v_has_account then clock_timestamp() else null end
  ) returning id into v_order_id;
  if v_has_account then
    update private.rental_accounts as a set lease_order_id = v_order_id, lease_until = v_expires_at
    where a.id = v_account.id;
  end if;
  insert into public.wallet_transactions (user_id, type, amount, note, order_id)
    values (v_user_id, 'purchase', v_rental.daily_rate, 'One-day rental: ' || v_product.name, v_order_id);
  return jsonb_build_object(
    'ok', true, 'order_id', v_order_id, 'product_name', v_product.name,
    'price', v_rental.daily_rate, 'balance', v_balance,
    'status', case when v_has_account then 'completed' else 'new' end,
    'created_at', clock_timestamp()
  );
end;
$$;

create or replace function public.admin_manual_assign_rental_key(p_order_id bigint, p_key_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_key_name text := btrim(coalesce(p_key_name, ''));
  v_encryption_key text;
  v_account_id bigint;
  v_expires_at timestamptz := clock_timestamp() + interval '1 day';
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_order_id is null or p_order_id <= 0 then raise exception 'Choose a valid rental order'; end if;
  if length(v_key_name) not between 1 and 4000 then
    return jsonb_build_object('ok', false, 'message', 'Enter a rental key name of 1 to 4,000 characters.');
  end if;
  select o.* into v_order from public.orders as o
    where o.id = p_order_id and o.product_type = 'rental' and o.status = 'new'
      and o.payment_status = 'paid'
      and (o.payment_method = 'wallet' or o.utr_number is not null)
      and o.rental_product_id is not null and o.rental_account_id is null
    for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This verified rental order is no longer awaiting manual delivery.');
  end if;
  select s.encryption_key into v_encryption_key
    from private.order_delivery_secrets as s where s.id = true;
  if coalesce(v_encryption_key, '') = '' then raise exception 'Order delivery encryption is not configured'; end if;

  insert into private.rental_accounts (
    rental_product_id, account_encrypted, lease_order_id, lease_until
  ) values (
    v_order.rental_product_id,
    extensions.pgp_sym_encrypt(v_key_name, v_encryption_key, 'cipher-algo=aes256'),
    v_order.id, v_expires_at
  ) returning id into v_account_id;
  update public.orders as o set status = 'completed', payment_status = 'paid',
    completed_at = clock_timestamp(), delivered_at = clock_timestamp(),
    rental_account_id = v_account_id, rental_expires_at = v_expires_at
  where o.id = v_order.id;
  return jsonb_build_object('ok', true, 'status', 'completed', 'expires_at', v_expires_at);
end;
$$;

create or replace function public.admin_list_rental_requests()
returns table(
  order_id bigint, customer_email text, software_name text, amount numeric,
  utr_number text, created_at timestamptz, guest_order boolean, status text,
  email_sent boolean, payment_status text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  return query
    select o.id, coalesce(u.email::text, o.guest_email, ''), o.product_name,
      o.amount, o.utr_number, coalesce(o.payment_submitted_at, o.created_at),
      o.guest_email is not null, o.status, o.guest_email_sent_at is not null,
      o.payment_status
    from public.orders as o
    left join auth.users as u on u.id = o.user_id
    where o.product_type = 'rental'
      and ((o.status = 'new' and o.utr_number is not null)
        or (o.status = 'new' and o.payment_status = 'paid'
          and o.payment_method = 'wallet' and o.rental_account_id is null)
        or (o.guest_email is not null and o.status = 'completed'
          and o.payment_status = 'paid' and o.guest_email_sent_at is null))
    order by coalesce(o.payment_submitted_at, o.created_at) desc, o.id desc;
end;
$$;

revoke all on function public.prepare_rental_payment_order(bigint, text, bigint) from public, anon;
grant execute on function public.prepare_rental_payment_order(bigint, text, bigint) to authenticated;
revoke all on function public.submit_rental_payment_utr(bigint, text) from public, anon;
grant execute on function public.submit_rental_payment_utr(bigint, text) to authenticated;
revoke all on function public.purchase_rental_with_wallet(bigint, numeric) from public, anon;
grant execute on function public.purchase_rental_with_wallet(bigint, numeric) to authenticated;
revoke all on function public.admin_manual_assign_rental_key(bigint, text) from public, anon;
grant execute on function public.admin_manual_assign_rental_key(bigint, text) to authenticated;
revoke all on function public.admin_list_rental_requests() from public, anon;
grant execute on function public.admin_list_rental_requests() to authenticated;

notify pgrst, 'reload schema';
commit;
