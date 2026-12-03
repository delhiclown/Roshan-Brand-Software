begin;

drop function if exists public.admin_list_rental_products();
create function public.admin_list_rental_products()
returns table(
  product_id bigint, software_name text, daily_rate numeric,
  available_count bigint, active_count bigint, in_stock boolean
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  return query
    select r.product_id, p.name, r.daily_rate,
      count(a.id) filter(where a.is_enabled and (a.lease_until is null or a.lease_until <= clock_timestamp())),
      count(a.id) filter(where a.is_enabled and a.lease_until > clock_timestamp()),
      p.in_stock and (p.stock_status is null or p.stock_status = 'available')
    from public.rental_products as r
    join public.products as p on p.id = r.product_id
    left join private.rental_accounts as a on a.rental_product_id = r.product_id
    where r.is_enabled
    group by r.product_id, p.name, r.daily_rate, p.in_stock, p.stock_status
    order by p.name;
end;
$$;
revoke all on function public.admin_list_rental_products() from public, anon, authenticated;
grant execute on function public.admin_list_rental_products() to authenticated;

drop function if exists public.list_available_rental_products();
create function public.list_available_rental_products()
returns table(
  product_id bigint, software_name text, image_url text,
  daily_rate numeric, available_count bigint, in_stock boolean
)
language sql
security definer
set search_path = ''
as $$
  select r.product_id, p.name, p.image_url, r.daily_rate,
    count(a.id) filter(where a.is_enabled and (a.lease_until is null or a.lease_until <= clock_timestamp())),
    p.in_stock and (p.stock_status is null or p.stock_status = 'available')
  from public.rental_products as r
  join public.products as p on p.id = r.product_id and lower(p.category) = 'software'
  left join private.rental_accounts as a on a.rental_product_id = r.product_id
  where r.is_enabled
  group by r.product_id, p.name, p.image_url, r.daily_rate, p.in_stock, p.stock_status
  order by p.name;
$$;

create or replace function public.admin_set_product_stock(
  p_product_id bigint, p_stock_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_in_stock boolean;
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_product_id is null or p_stock_status is null
     or p_stock_status not in ('available', 'out_of_stock') then
    return jsonb_build_object('ok', false, 'message', 'Choose a valid stock status.');
  end if;
  v_in_stock := p_stock_status = 'available';
  update public.products
    set in_stock = v_in_stock, stock_status = p_stock_status
    where id = p_product_id;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This product could not be found.');
  end if;
  return jsonb_build_object('ok', true, 'in_stock', v_in_stock, 'stock_status', p_stock_status);
end;
$$;
revoke all on function public.list_available_rental_products() from public, anon, authenticated;
grant execute on function public.list_available_rental_products() to anon, authenticated;

create or replace function public.create_rental_order(p_product_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_rental public.rental_products%rowtype;
  v_order_id bigint;
  v_payment_timeout integer := 30;
begin
  if v_user_id is null then raise exception 'Sign in required'; end if;
  if p_product_id is null or p_product_id <= 0 then raise exception 'Choose a valid rental product'; end if;
  select r.* into v_rental from public.rental_products as r
    where r.product_id = p_product_id and r.is_enabled for share;
  if not found then return jsonb_build_object('ok', false, 'message', 'This rental is unavailable'); end if;
  select p.* into v_product from public.products as p
    where p.id = p_product_id and lower(p.category) = 'software'
      and p.in_stock and (p.stock_status is null or p.stock_status = 'available')
    for share;
  if not found then return jsonb_build_object('ok', false, 'message', 'This rental is out of stock'); end if;

  insert into public.orders (
    user_id, product_id, product_name, product_type, price, amount, status,
    payment_method, payment_status, quantity, coupon_code, discount_percent,
    original_price, rental_product_id, payment_expires_at
  ) values (
    v_user_id, v_product.id, v_product.name, 'rental', v_rental.daily_rate, v_rental.daily_rate,
    'unpaid', 'upi_qr', 'pending', 1, null, 0, null,
    v_rental.product_id, clock_timestamp() + make_interval(mins => v_payment_timeout)
  ) returning id into v_order_id;
  return jsonb_build_object(
    'ok', true, 'order_id', v_order_id, 'product_name', v_product.name,
    'amount', v_rental.daily_rate,
    'payment_expires_at', clock_timestamp() + make_interval(mins => v_payment_timeout)
  );
end;
$$;

create or replace function public.guest_create_order(
  p_type text,
  p_product_id bigint,
  p_used_key_id bigint,
  p_plan_code text,
  p_email text,
  p_whatsapp text,
  p_access_hash text,
  p_device_hash text,
  p_ip_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_whatsapp text := nullif(btrim(coalesce(p_whatsapp, '')), '');
  v_product public.products%rowtype;
  v_used_key private.used_key_inventory%rowtype;
  v_rental public.rental_products%rowtype;
  v_order public.orders%rowtype;
  v_timeout integer;
  v_checkout_price numeric(12, 2);
  v_plan_code text := lower(btrim(coalesce(p_plan_code, '')));
  v_plan_label text;
  v_plan_mrp numeric(12, 2);
  v_now timestamptz := clock_timestamp();
  v_type text := lower(btrim(coalesce(p_type, '')));
begin
  if v_type not in ('product', 'used_key', 'rental') then
    return jsonb_build_object('ok', false, 'message', 'This item is not available for guest checkout.');
  end if;
  if v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]{2,}$'
     or length(v_email) > 254 then
    return jsonb_build_object('ok', false, 'message', 'Enter a valid email address.');
  end if;
  if length(coalesce(v_whatsapp, '')) > 24
     or (v_whatsapp is not null and v_whatsapp !~ '^\+?[0-9 ()-]{8,23}$') then
    return jsonb_build_object('ok', false, 'message', 'Enter a valid WhatsApp number or leave it blank.');
  end if;
  if coalesce(p_access_hash, '') !~ '^[0-9a-f]{64}$'
     or coalesce(p_device_hash, '') !~ '^[0-9a-f]{64}$'
     or coalesce(p_ip_hash, '') !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('ok', false, 'message', 'Guest checkout could not verify this request.');
  end if;
  if not coalesce((
    select s.enable_upi_qr and length(btrim(s.upi_id)) > 0 and length(btrim(s.upi_payee_name)) > 0
    from public.settings as s where s.id = true
  ), false) then
    return jsonb_build_object('ok', false, 'message', 'UPI QR payments are currently unavailable.');
  end if;

  if v_type = 'used_key' then
    if p_used_key_id is null or p_used_key_id <= 0 then
      return jsonb_build_object('ok', false, 'message', 'Choose an available Used Key.');
    end if;
    select k.* into v_used_key
    from private.used_key_inventory as k
    where k.id = p_used_key_id and k.status = 'available' and k.is_visible
      and k.expires_on >= (timezone('Asia/Kolkata', v_now))::date and k.validity_days > 0
      and exists (select 1 from public.product_download_links as d where d.product_id = k.product_id)
    for update;
    if not found then return jsonb_build_object('ok', false, 'message', 'This Used Key is no longer available.'); end if;
    select p.* into v_product from public.products as p
      where p.id = v_used_key.product_id and lower(p.category) = 'software';
    if not found then return jsonb_build_object('ok', false, 'message', 'This Software product is unavailable.'); end if;
  elsif v_type = 'rental' then
    if p_product_id is null or p_product_id <= 0 then
      return jsonb_build_object('ok', false, 'message', 'Choose available rental software.');
    end if;
    select r.* into v_rental from public.rental_products as r
      where r.product_id = p_product_id and r.is_enabled for share;
    if not found then return jsonb_build_object('ok', false, 'message', 'This rental is unavailable.'); end if;
    select p.* into v_product from public.products as p
      where p.id = p_product_id and lower(p.category) = 'software'
        and p.in_stock and (p.stock_status is null or p.stock_status = 'available')
      for share;
    if not found then return jsonb_build_object('ok', false, 'message', 'This rental is out of stock.'); end if;
  else
    if p_product_id is null or p_product_id <= 0 then
      return jsonb_build_object('ok', false, 'message', 'Choose an available product.');
    end if;
    select p.* into v_product from public.products as p
      where p.id = p_product_id and p.in_stock
        and lower(p.category) in ('software', 'vps', 'windows-vps', 'proxy', 'residential')
      for share;
    if not found then
      return jsonb_build_object('ok', false, 'message', 'This product is no longer available for guest checkout.');
    end if;
    if lower(v_product.category) = 'software' then
      if v_plan_code not in ('2_pnr_30_days', '4_pnr_30_days', '6_pnr_30_days') then
        return jsonb_build_object('ok', false, 'message', 'Choose a valid 30-day Software PNR plan.');
      end if;
      if v_plan_code = '2_pnr_30_days' and v_product.plan_2_pnr_enabled then
        v_checkout_price := v_product.plan_2_pnr_price;
        v_plan_mrp := v_product.plan_2_pnr_mrp;
        v_plan_label := '2 PNR 30 DAYS';
      elsif v_plan_code = '4_pnr_30_days' and v_product.plan_4_pnr_enabled then
        v_checkout_price := v_product.plan_4_pnr_price;
        v_plan_mrp := v_product.plan_4_pnr_mrp;
        v_plan_label := '4 PNR 30 DAYS';
      elsif v_plan_code = '6_pnr_30_days' and v_product.plan_6_pnr_enabled then
        v_checkout_price := v_product.plan_6_pnr_price;
        v_plan_mrp := v_product.plan_6_pnr_mrp;
        v_plan_label := '6 PNR 30 DAYS';
      else
        return jsonb_build_object('ok', false, 'message', 'This PNR plan is not currently available.');
      end if;
      if v_checkout_price is null or v_checkout_price <= 0 then
        return jsonb_build_object('ok', false, 'message', 'The selected PNR plan has no valid price.');
      end if;
    else
      if v_plan_code <> '' then
        return jsonb_build_object('ok', false, 'message', 'PNR plans are only available for Software products.');
      end if;
      if v_product.price is null or v_product.price <= 0 then
        return jsonb_build_object('ok', false, 'message', 'This product is no longer available for guest checkout.');
      end if;
      v_checkout_price := v_product.price;
    end if;
  end if;

  select c.payment_timeout_minutes into v_timeout
  from public.payment_timer_config as c where c.id = true;
  v_timeout := case when v_type = 'rental' then 30 else coalesce(v_timeout, 10) end;
  insert into public.orders (
    user_id, guest_email, guest_whatsapp, guest_access_hash, guest_device_hash, guest_ip_hash,
    product_id, product_name, product_type, price, amount, status,
    payment_method, payment_status, quantity, coupon_code, discount_percent,
    original_price, created_at, payment_expires_at, used_key_id,
    used_key_validity_days, used_key_expires_on, used_key_fingerprint, rental_product_id,
    used_key_remaining_days, software_plan_code, software_plan_label, software_plan_mrp
  ) values (
    null, v_email, v_whatsapp, p_access_hash, p_device_hash, p_ip_hash,
    v_product.id, v_product.name,
    case when v_type = 'rental' then 'rental' else lower(v_product.category) end,
    case when v_type = 'used_key' then v_used_key.price
      when v_type = 'rental' then v_rental.daily_rate else v_checkout_price end,
    case when v_type = 'used_key' then v_used_key.price
      when v_type = 'rental' then v_rental.daily_rate else v_checkout_price end,
    case when v_type = 'used_key' then 'pending_payment' else 'unpaid' end,
    'upi_qr', 'pending', 1, null, 0,
    case when v_type = 'used_key' then v_used_key.regular_price
      when v_type = 'rental' then null else v_checkout_price end,
    v_now, v_now + make_interval(mins => v_timeout),
    case when v_type = 'used_key' then v_used_key.id end,
    case when v_type = 'used_key' then v_used_key.validity_days end,
    null,
    case when v_type = 'used_key' then v_used_key.license_key_fingerprint end,
    case when v_type = 'rental' then v_product.id end,
    case when v_type = 'used_key' then v_used_key.validity_days end,
    case when v_type = 'product' and lower(v_product.category) = 'software' then v_plan_code end,
    case when v_type = 'product' and lower(v_product.category) = 'software' then v_plan_label end,
    case when v_type = 'product' and lower(v_product.category) = 'software' then v_plan_mrp end
  ) returning * into v_order;

  if v_type = 'used_key' then
    update private.used_key_inventory as k
    set status = 'reserved', reserved_order_id = v_order.id, updated_at = v_now
    where k.id = v_used_key.id and k.status = 'available' and k.is_visible
      and k.reserved_order_id is null;
    if not found then raise exception 'This used key is no longer available.'; end if;
  end if;

  return jsonb_build_object(
    'ok', true, 'order_id', v_order.id, 'product_id', v_order.product_id,
    'product_name', v_order.product_name, 'product_type', v_order.product_type,
    'software_plan_code', v_order.software_plan_code,
    'software_plan_label', v_order.software_plan_label,
    'amount', v_order.amount, 'status', v_order.status,
    'payment_expires_at', v_order.payment_expires_at, 'server_now', v_now
  );
end;
$$;

create or replace function public.admin_review_rental_payment(
  p_order_id bigint, p_approve boolean, p_reason text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_account private.rental_accounts%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_order_id is null or p_order_id <= 0 then raise exception 'Choose a valid rental order'; end if;
  select o.* into v_order from public.orders as o
    where o.id = p_order_id and o.product_type = 'rental' and o.status = 'new'
      and o.payment_status = 'pending' and o.utr_number is not null
    for update;
  if not found then return jsonb_build_object('ok', false, 'message', 'Only unverified rental payment requests can be reviewed'); end if;
  if p_approve is distinct from true then
    if length(v_reason) not between 3 and 1000 then
      return jsonb_build_object('ok', false, 'message', 'Enter a rejection reason between 3 and 1,000 characters');
    end if;
    update public.orders as o set status = 'rejected', payment_status = 'rejected',
      reject_reason = v_reason, completed_at = null, rental_account_id = null, rental_expires_at = null
    where o.id = v_order.id;
    update public.coupons as c set status = case when c.expires_at > clock_timestamp() then 'unused' else 'expired' end,
      used_at = null, used_order_id = null where c.used_order_id = v_order.id;
    return jsonb_build_object('ok', true, 'status', 'rejected');
  end if;

  select a.* into v_account from private.rental_accounts as a
    where a.rental_product_id = v_order.rental_product_id and a.is_enabled
      and (a.lease_until is null or a.lease_until <= clock_timestamp())
    order by a.id
    for update skip locked
    limit 1;
  if not found then
    update public.orders as o set payment_status = 'paid', completed_at = null,
      delivered_at = null, rental_account_id = null, rental_expires_at = null
    where o.id = v_order.id;
    return jsonb_build_object(
      'ok', true, 'status', 'manual_delivery_required',
      'message', 'Payment verified. Enter a manual rental key name to complete delivery.'
    );
  end if;
  update private.rental_accounts as a set
    lease_order_id = v_order.id, lease_until = clock_timestamp() + interval '1 day'
  where a.id = v_account.id;
  update public.orders as o set status = 'completed', payment_status = 'paid',
    completed_at = clock_timestamp(), delivered_at = clock_timestamp(),
    rental_account_id = v_account.id, rental_expires_at = clock_timestamp() + interval '1 day'
  where o.id = v_order.id;
  return jsonb_build_object('ok', true, 'status', 'completed', 'expires_at', clock_timestamp() + interval '1 day');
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
      and o.payment_status = 'paid' and o.utr_number is not null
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

drop function if exists public.admin_list_rental_requests();
create function public.admin_list_rental_requests()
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
      o.amount, o.utr_number, o.payment_submitted_at, o.guest_email is not null,
      o.status, o.guest_email_sent_at is not null, o.payment_status
    from public.orders as o
    left join auth.users as u on u.id = o.user_id
    where o.product_type = 'rental'
      and ((o.status = 'new' and o.utr_number is not null)
        or (o.guest_email is not null and o.status = 'completed' and o.payment_status = 'paid'
          and o.guest_email_sent_at is null))
    order by o.payment_submitted_at desc, o.id desc;
end;
$$;

create or replace function public.admin_order_request_counts()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  return (
    select jsonb_build_object(
      'new', count(*) filter (where status = 'new'),
      'completed', count(*) filter (where status = 'completed'),
      'rejected', count(*) filter (where status = 'rejected'),
      'all', count(*)
    )
    from public.orders as o
    left join public.products as p on p.id = o.product_id
    where o.status in ('new', 'completed', 'rejected')
      and ((o.utr_number is not null and coalesce(o.product_type, p.category, '') in ('software', 'vps'))
        or o.offer_claim_id is not null)
  );
end;
$$;

drop function if exists public.admin_list_order_requests(text, text, integer, integer);
create function public.admin_list_order_requests(
  p_status text default 'all', p_search text default '', p_page integer default 1, p_page_size integer default 20
)
returns table(
  id bigint, user_id uuid, customer text, product_id bigint, product_name text,
  product_type text, used_key_id bigint, used_key_remaining_days integer, amount numeric, utr_number text,
  payment_submitted_at timestamptz, created_at timestamptz, status text, total_count bigint,
  software_plan_label text
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_search text := left(btrim(coalesce(p_search, '')), 120);
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_status not in ('all', 'new', 'completed', 'rejected') then
    raise exception 'Invalid order request status.';
  end if;
  if p_page < 1 or p_page_size < 1 or p_page_size > 50 then
    raise exception 'Invalid pagination parameters.';
  end if;
  return query
    with filtered as (
      select o.id, o.user_id, coalesce(u.email::text, o.guest_email, 'Customer') customer,
        o.product_id,
        case when o.used_key_id is not null then coalesce(p.name, o.product_name) else o.product_name end product_name,
        case when o.used_key_id is not null then 'used_key' else coalesce(o.product_type, p.category, '') end product_type,
        o.used_key_id,
        case when o.used_key_id is not null
          then case when o.used_key_expires_on is not null
            then greatest(o.used_key_expires_on - (timezone('Asia/Kolkata', clock_timestamp()))::date, 0)
            else coalesce(o.used_key_remaining_days, o.used_key_validity_days)
          end
        end as used_key_remaining_days,
        o.amount, o.utr_number, o.payment_submitted_at, o.created_at, o.status,
        o.software_plan_label
      from public.orders as o
      left join auth.users as u on u.id = o.user_id
      left join public.products as p on p.id = o.product_id
      where (
        (o.status in ('new', 'completed', 'rejected') and o.utr_number is not null
          and coalesce(o.product_type, p.category, '') in ('software', 'vps'))
        or (o.status in ('new', 'completed', 'rejected') and o.offer_claim_id is not null)
      )
        and (p_status = 'all' or o.status = p_status)
        and (v_search = '' or o.id::text ilike '%' || v_search || '%'
          or coalesce(u.email::text, o.guest_email, '') ilike '%' || v_search || '%'
          or coalesce(o.utr_number, '') ilike '%' || v_search || '%'
          or coalesce(o.used_key_id::text, '') ilike '%' || v_search || '%'
          or coalesce(o.software_plan_label, '') ilike '%' || v_search || '%')
    )
    select f.id, f.user_id, f.customer, f.product_id, f.product_name, f.product_type,
      f.used_key_id, f.used_key_remaining_days, f.amount, f.utr_number,
      f.payment_submitted_at, f.created_at, f.status, count(*) over(), f.software_plan_label
    from filtered as f
    order by case f.status when 'new' then 0 when 'completed' then 1 else 2 end,
      f.payment_submitted_at desc nulls last, f.created_at desc
    offset (p_page - 1) * p_page_size limit p_page_size;
end;
$$;

revoke all on function public.admin_manual_assign_rental_key(bigint, text) from public, anon;
grant execute on function public.admin_manual_assign_rental_key(bigint, text) to authenticated;
revoke all on function public.admin_list_rental_requests() from public, anon;
grant execute on function public.admin_list_rental_requests() to authenticated;
revoke all on function public.admin_list_order_requests(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_order_requests(text, text, integer, integer) to authenticated;
notify pgrst, 'reload schema';

commit;
