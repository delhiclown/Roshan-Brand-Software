begin;

create or replace function public.admin_list_rental_products()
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
      count(a.id) filter(where a.is_enabled and (a.lease_until is null or a.lease_until <= statement_timestamp())),
      count(a.id) filter(where a.is_enabled and a.lease_until > statement_timestamp()),
      p.in_stock and (p.stock_status is null or p.stock_status = 'available')
    from public.rental_products as r
    join public.products as p on p.id = r.product_id
    left join private.rental_accounts as a on a.rental_product_id = r.product_id
    where r.is_enabled
    group by r.product_id, p.name, r.daily_rate, p.in_stock, p.stock_status
    order by p.name;
end;
$$;

drop function if exists public.list_available_rental_products();
create function public.list_available_rental_products()
returns table(
  product_id bigint, software_name text, image_url text,
  daily_rate numeric, available_count bigint, active_count bigint, in_stock boolean
)
language sql
security definer
set search_path = ''
as $$
  select r.product_id, p.name, p.image_url, r.daily_rate,
    count(a.id) filter(where a.is_enabled and (a.lease_until is null or a.lease_until <= statement_timestamp())),
    count(a.id) filter(where a.is_enabled and a.lease_until > statement_timestamp()),
    p.in_stock and (p.stock_status is null or p.stock_status = 'available')
  from public.rental_products as r
  join public.products as p on p.id = r.product_id and lower(p.category) = 'software'
  left join private.rental_accounts as a on a.rental_product_id = r.product_id
  where r.is_enabled
  group by r.product_id, p.name, p.image_url, r.daily_rate, p.in_stock, p.stock_status
  order by p.name;
$$;

revoke all on function public.list_available_rental_products() from public, anon, authenticated;
grant execute on function public.list_available_rental_products() to anon, authenticated;
notify pgrst, 'reload schema';

commit;
