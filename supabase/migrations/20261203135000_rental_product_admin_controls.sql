begin;

create or replace function public.admin_list_rental_products()
returns table(
  product_id bigint,
  software_name text,
  daily_rate numeric,
  available_count bigint,
  active_count bigint,
  in_stock boolean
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
    join public.products as p on p.id = r.product_id and lower(p.category) = 'software'
    left join private.rental_accounts as a on a.rental_product_id = r.product_id
    where r.is_enabled
    group by r.product_id, p.name, r.daily_rate, p.in_stock, p.stock_status
    order by p.name;
end;
$$;

create or replace function public.admin_disable_rental_product(p_product_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_product_id is null or p_product_id <= 0 then
    raise exception 'Choose a valid rental product';
  end if;

  update public.rental_products as r
  set is_enabled = false, updated_at = clock_timestamp()
  where r.product_id = p_product_id and r.is_enabled;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Rental product not found or already removed.');
  end if;

  return jsonb_build_object('ok', true, 'product_id', p_product_id);
end;
$$;

revoke all on function public.admin_list_rental_products() from public, anon;
revoke all on function public.admin_disable_rental_product(bigint) from public, anon;
grant execute on function public.admin_list_rental_products() to authenticated;
grant execute on function public.admin_disable_rental_product(bigint) to authenticated;

notify pgrst, 'reload schema';

commit;
