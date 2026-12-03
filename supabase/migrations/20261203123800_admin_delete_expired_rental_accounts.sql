begin;

create or replace function public.admin_list_rental_accounts()
returns table(
  account_id bigint,
  product_id bigint,
  lease_until timestamptz,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;

  return query
    select a.id, a.rental_product_id, a.lease_until, a.created_at
    from private.rental_accounts as a
    where a.is_enabled
    order by a.rental_product_id, a.id;
end;
$$;

create or replace function public.admin_disable_rental_account(p_account_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.rental_accounts%rowtype;
begin
  if not public.is_store_admin() then raise exception 'Admin access required'; end if;
  if p_account_id is null or p_account_id <= 0 then
    raise exception 'Choose a valid rental ID';
  end if;

  select a.* into v_account
  from private.rental_accounts as a
  where a.id = p_account_id and a.is_enabled
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Rental ID not found or already deleted.');
  end if;
  if v_account.lease_until > clock_timestamp() then
    return jsonb_build_object('ok', false, 'message', 'This rental ID is currently in use and cannot be deleted.');
  end if;

  update private.rental_accounts as a
  set is_enabled = false
  where a.id = p_account_id;

  return jsonb_build_object('ok', true, 'account_id', p_account_id);
end;
$$;

revoke all on function public.admin_list_rental_accounts() from public, anon;
revoke all on function public.admin_disable_rental_account(bigint) from public, anon;
grant execute on function public.admin_list_rental_accounts() to authenticated;
grant execute on function public.admin_disable_rental_account(bigint) to authenticated;

notify pgrst, 'reload schema';

commit;
