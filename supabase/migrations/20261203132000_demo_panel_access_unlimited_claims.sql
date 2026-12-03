begin;

alter table private.demo_key_inventory
  add column if not exists panel_username_encrypted bytea,
  add column if not exists panel_password_encrypted bytea;

alter table private.demo_key_claims
  drop constraint if exists demo_key_claims_email_product_unique;

alter table private.guest_demo_claims
  drop constraint if exists guest_demo_claims_email_hash_claim_day_key,
  drop constraint if exists guest_demo_claims_device_hash_claim_day_key,
  drop constraint if exists guest_demo_claims_ip_hash_claim_day_key;

create or replace function private.save_demo_key_access(
  p_product_id bigint,
  p_download_url text,
  p_license_key text,
  p_validity_days integer,
  p_panel_username text,
  p_panel_password text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_encryption_key text;
  v_existing_license_key text;
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_product_id is null or p_product_id <= 0
     or not exists(
       select 1 from public.products as p
       where p.id = p_product_id and lower(p.category) = 'software'
     ) then
    raise exception 'Choose an existing Software product';
  end if;
  if p_download_url is null or length(p_download_url) > 2048
     or p_download_url !~* '^https?://[^[:space:]]+$' then
    raise exception 'Enter a valid HTTP or HTTPS download link';
  end if;
  if p_license_key is null or length(btrim(p_license_key)) not between 1 and 4000 then
    raise exception 'Demo key must contain 1 to 4,000 characters';
  end if;
  if p_validity_days is not null and p_validity_days not between 1 and 36500 then
    raise exception 'Demo days must be between 1 and 36,500';
  end if;
  if p_panel_username is null or length(btrim(p_panel_username)) not between 1 and 256
     or p_panel_password is null or length(p_panel_password) not between 1 and 1000
     or length(btrim(p_panel_password)) = 0 then
    raise exception 'Enter a panel username and password';
  end if;

  select s.encryption_key into v_encryption_key
  from private.order_delivery_secrets as s where s.id = true;
  if coalesce(v_encryption_key, '') = '' then
    raise exception 'Order delivery encryption is not configured';
  end if;

  select extensions.pgp_sym_decrypt(i.license_key_encrypted, v_encryption_key)
  into v_existing_license_key
  from private.demo_key_inventory as i
  where i.product_id = p_product_id;
  if exists(
    select 1 from private.demo_key_claims as c where c.product_id = p_product_id
  ) and v_existing_license_key is distinct from btrim(p_license_key) then
    raise exception 'This demo key has existing claims; its key cannot be replaced';
  end if;

  insert into public.product_download_links (product_id, download_url)
  values (p_product_id, btrim(p_download_url))
  on conflict (product_id) do update set
    download_url = excluded.download_url,
    updated_at = clock_timestamp();

  insert into private.demo_key_inventory as inventory (
    product_id, license_key_encrypted, validity_days,
    panel_username_encrypted, panel_password_encrypted, updated_at
  )
  values (
    p_product_id,
    extensions.pgp_sym_encrypt(btrim(p_license_key), v_encryption_key, 'cipher-algo=aes256'),
    p_validity_days,
    extensions.pgp_sym_encrypt(btrim(p_panel_username), v_encryption_key, 'cipher-algo=aes256'),
    extensions.pgp_sym_encrypt(p_panel_password, v_encryption_key, 'cipher-algo=aes256'),
    clock_timestamp()
  )
  on conflict (product_id) do update set
    license_key_encrypted = excluded.license_key_encrypted,
    validity_days = excluded.validity_days,
    panel_username_encrypted = excluded.panel_username_encrypted,
    panel_password_encrypted = excluded.panel_password_encrypted,
    updated_at = clock_timestamp();

  return jsonb_build_object('ok', true, 'product_id', p_product_id);
end;
$$;

create or replace function public.admin_save_demo_key_with_access(
  p_product_id bigint,
  p_download_url text,
  p_license_key text,
  p_validity_days integer,
  p_panel_username text,
  p_panel_password text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  return private.save_demo_key_access(
    p_product_id, p_download_url, p_license_key, p_validity_days,
    p_panel_username, p_panel_password
  );
end;
$$;

create or replace function public.admin_save_custom_demo_key_with_access(
  p_software_name text,
  p_download_url text,
  p_license_key text,
  p_validity_days integer,
  p_image_url text,
  p_panel_username text,
  p_panel_password text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id bigint;
  v_existing_demo_only boolean;
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_software_name is null or length(btrim(p_software_name)) not between 1 and 120 then
    raise exception 'Software name must contain 1 to 120 characters';
  end if;
  if p_image_url is not null and (
    length(p_image_url) > 2048 or p_image_url !~* '^https?://[^[:space:]]+$'
  ) then
    raise exception 'Enter a valid HTTP or HTTPS software photo URL';
  end if;

  select p.id, p.demo_only
  into v_product_id, v_existing_demo_only
  from public.products as p
  where lower(p.category) = 'software' and lower(p.name) = lower(btrim(p_software_name))
  order by p.id
  limit 1;

  if found and not v_existing_demo_only then
    raise exception 'A Software product with this name already exists; choose it from the list';
  end if;

  if not found then
    insert into public.products (
      category, name, description, price, selling_price, in_stock,
      sort_order, show_stats, demo_only
    )
    values (
      'software', btrim(p_software_name), 'Demo-only software', 0, 0, true,
      coalesce((select max(p.sort_order) + 1 from public.products as p where lower(p.category) = 'software'), 0),
      false, true
    )
    returning id into v_product_id;
  end if;

  if p_image_url is not null then
    update public.products set image_url = p_image_url where id = v_product_id;
  end if;

  return private.save_demo_key_access(
    v_product_id, p_download_url, p_license_key, p_validity_days,
    p_panel_username, p_panel_password
  );
end;
$$;

create or replace function public.claim_demo_key(p_product_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email_normalized text;
  v_encryption_key text;
  v_license_key text;
  v_panel_username text;
  v_panel_password text;
  v_software_name text;
  v_image_url text;
  v_download_url text;
  v_validity_days integer;
  v_claim_id bigint;
begin
  if v_user_id is null then raise exception 'Sign in with Google using a Gmail account to claim a demo key'; end if;
  if coalesce(auth.jwt()->'app_metadata'->>'provider', '') <> 'google' then
    raise exception 'Sign in with Google to claim a demo key';
  end if;
  if p_product_id is null or p_product_id <= 0 then
    return jsonb_build_object('ok', false, 'message', 'Choose an available demo key');
  end if;

  select lower(btrim(u.email)) into v_email_normalized
  from auth.users as u where u.id = v_user_id;
  if v_email_normalized is null or v_email_normalized !~ '^[^@]+@gmail[.]com$' then
    raise exception 'A Gmail account is required to claim a demo key';
  end if;

  select s.encryption_key into v_encryption_key
  from private.order_delivery_secrets as s where s.id = true;
  if coalesce(v_encryption_key, '') = '' then
    raise exception 'Order delivery encryption is not configured';
  end if;

  select p.name, p.image_url, i.validity_days, d.download_url,
    extensions.pgp_sym_decrypt(i.license_key_encrypted, v_encryption_key),
    extensions.pgp_sym_decrypt(i.panel_username_encrypted, v_encryption_key),
    extensions.pgp_sym_decrypt(i.panel_password_encrypted, v_encryption_key)
  into v_software_name, v_image_url, v_validity_days, v_download_url,
    v_license_key, v_panel_username, v_panel_password
  from private.demo_key_inventory as i
  join public.products as p on p.id = i.product_id
  join public.product_download_links as d on d.product_id = p.id
  where i.product_id = p_product_id
    and lower(p.category) = 'software' and p.in_stock is distinct from false
    and coalesce(btrim(d.download_url), '') <> '';
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This demo key is not available');
  end if;
  if v_panel_username is null or v_panel_password is null then
    return jsonb_build_object('ok', false, 'message', 'This demo panel login is not configured yet. Please contact support.');
  end if;

  insert into private.demo_key_claims (user_id, email_normalized, product_id)
  values (v_user_id, v_email_normalized, p_product_id)
  on conflict (user_id, product_id) do update set
    email_normalized = excluded.email_normalized,
    claimed_at = clock_timestamp()
  returning id into v_claim_id;

  return jsonb_build_object(
    'ok', true, 'claim_id', v_claim_id, 'software_name', v_software_name,
    'image_url', v_image_url, 'license_key', v_license_key,
    'panel_username', v_panel_username, 'panel_password', v_panel_password,
    'download_link', v_download_url, 'validity_days', v_validity_days
  );
end;
$$;

drop function if exists public.my_demo_keys();
create function public.my_demo_keys()
returns table(
  claim_id bigint,
  software_name text,
  license_key text,
  download_link text,
  validity_days integer,
  claimed_at timestamptz,
  panel_username text,
  panel_password text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_encryption_key text;
begin
  if v_user_id is null then raise exception 'Sign in required'; end if;
  select s.encryption_key into v_encryption_key
  from private.order_delivery_secrets as s where s.id = true;
  if coalesce(v_encryption_key, '') = '' then
    raise exception 'Order delivery encryption is not configured';
  end if;
  return query
    select c.id, p.name,
      extensions.pgp_sym_decrypt(i.license_key_encrypted, v_encryption_key),
      d.download_url, i.validity_days, c.claimed_at,
      extensions.pgp_sym_decrypt(i.panel_username_encrypted, v_encryption_key),
      extensions.pgp_sym_decrypt(i.panel_password_encrypted, v_encryption_key)
    from private.demo_key_claims as c
    join private.demo_key_inventory as i on i.product_id = c.product_id
    join public.products as p on p.id = c.product_id
    left join public.product_download_links as d on d.product_id = c.product_id
    where c.user_id = v_user_id
    order by c.claimed_at desc;
end;
$$;

create or replace function public.guest_claim_demo_key(
  p_product_id bigint, p_email text, p_email_hash text, p_device_hash text, p_ip_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_software_name text;
  v_download_url text;
  v_license_key text;
  v_panel_username text;
  v_panel_password text;
  v_validity_days integer;
  v_encryption_key text;
begin
  if p_product_id is null or p_product_id <= 0
     or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]{2,}$'
     or length(v_email) > 254
     or coalesce(p_email_hash, '') !~ '^[0-9a-f]{64}$'
     or coalesce(p_device_hash, '') !~ '^[0-9a-f]{64}$'
     or coalesce(p_ip_hash, '') !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('ok', false, 'message', 'Demo claim could not verify this request.');
  end if;

  select s.encryption_key into v_encryption_key
  from private.order_delivery_secrets as s where s.id = true;
  if coalesce(v_encryption_key, '') = '' then
    raise exception 'Order delivery encryption is not configured';
  end if;

  select p.name, d.download_url, i.validity_days,
    extensions.pgp_sym_decrypt(i.license_key_encrypted, v_encryption_key),
    extensions.pgp_sym_decrypt(i.panel_username_encrypted, v_encryption_key),
    extensions.pgp_sym_decrypt(i.panel_password_encrypted, v_encryption_key)
  into v_software_name, v_download_url, v_validity_days,
    v_license_key, v_panel_username, v_panel_password
  from private.demo_key_inventory as i
  join public.products as p on p.id = i.product_id
  join public.product_download_links as d on d.product_id = p.id
  where i.product_id = p_product_id
    and lower(p.category) = 'software' and p.in_stock is distinct from false
    and coalesce(btrim(d.download_url), '') <> '';
  if not found then
    return jsonb_build_object('ok', false, 'message', 'This demo key is not available.');
  end if;
  if v_panel_username is null or v_panel_password is null then
    return jsonb_build_object('ok', false, 'message', 'This demo panel login is not configured yet. Please contact support.');
  end if;

  insert into private.guest_demo_claims (product_id, email_hash, device_hash, ip_hash, claim_day)
  values (p_product_id, p_email_hash, p_device_hash, p_ip_hash, (timezone('utc', clock_timestamp()))::date);

  return jsonb_build_object(
    'ok', true, 'product_id', p_product_id, 'software_name', v_software_name,
    'license_key', v_license_key, 'panel_username', v_panel_username,
    'panel_password', v_panel_password, 'download_link', v_download_url,
    'validity_days', v_validity_days
  );
end;
$$;

revoke all on function private.save_demo_key_access(bigint, text, text, integer, text, text) from public, anon, authenticated;
revoke all on function public.admin_save_demo_key_with_access(bigint, text, text, integer, text, text) from public, anon;
revoke all on function public.admin_save_custom_demo_key_with_access(text, text, text, integer, text, text, text) from public, anon;
revoke all on function public.claim_demo_key(bigint) from public, anon;
revoke all on function public.my_demo_keys() from public, anon;
revoke all on function public.guest_claim_demo_key(bigint, text, text, text, text) from public, anon, authenticated;

grant execute on function public.admin_save_demo_key_with_access(bigint, text, text, integer, text, text) to authenticated;
grant execute on function public.admin_save_custom_demo_key_with_access(text, text, text, integer, text, text, text) to authenticated;
grant execute on function public.claim_demo_key(bigint) to authenticated;
grant execute on function public.my_demo_keys() to authenticated;
grant execute on function public.guest_claim_demo_key(bigint, text, text, text, text) to service_role;

notify pgrst, 'reload schema';

commit;
