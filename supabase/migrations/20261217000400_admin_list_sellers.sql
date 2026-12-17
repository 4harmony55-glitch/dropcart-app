-- Admin-only seller list. The owner link (sellers.user_id) is deliberately hidden
-- from ordinary signed-in users, so the admin screen reads it through this
-- function instead of selecting the column directly.
create or replace function public.admin_list_sellers(p_statuses text[])
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  if not private.is_admin() then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'seller_id', a.seller_id,
      'status', a.status,
      'tier', a.tier,
      'commission_bps', a.commission_bps,
      'phone', a.phone,
      'approved_at', a.approved_at,
      'business_name', s.business_name,
      'description', s.description,
      'created_at', s.created_at,
      'user_id', s.user_id,
      'owner_name', p.full_name,
      'owner_email', p.email,
      'product_count', (select count(*) from public.products x where x.seller_id = s.id)
    ) order by s.created_at desc)
    from public.seller_accounts a
    join public.sellers s on s.id = a.seller_id and not s.is_house
    left join public.profiles p on p.id = s.user_id
    where a.status::text = any (p_statuses)
  ), '[]'::jsonb);
end
$function$;

revoke all on function public.admin_list_sellers(text[]) from public, anon;
grant execute on function public.admin_list_sellers(text[]) to authenticated, service_role;
