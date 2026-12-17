-- One admin-only call that returns every number the admin dashboard needs,
-- including two integrity checks that must always be 0.
create or replace function public.admin_dashboard_stats()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  tz    constant text := 'Africa/Lagos';
  today date := (now() at time zone 'Africa/Lagos')::date;
  r     jsonb;
  x     jsonb;
begin
  if not private.is_admin() then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  -- Money that has really come in: paid, not cancelled.
  with paid as (
    select (o.subtotal_kobo - o.discount_kobo + o.delivery_fee_kobo) as val,
           (coalesce(o.paid_at, o.created_at) at time zone tz)::date as d
    from public.orders o
    where o.payment_status = 'paid' and o.fulfilment_status <> 'cancelled'
  )
  select jsonb_build_object(
    'revenue_all_kobo',        coalesce(sum(val), 0),
    'orders_paid',             count(*),
    'revenue_today_kobo',      coalesce(sum(val) filter (where d = today), 0),
    'orders_today_paid',       count(*) filter (where d = today),
    'revenue_week_kobo',       coalesce(sum(val) filter (where d > today - 7), 0),
    'orders_week_paid',        count(*) filter (where d > today - 7),
    'revenue_prev_week_kobo',  coalesce(sum(val) filter (where d > today - 14 and d <= today - 7), 0),
    'revenue_month_kobo',      coalesce(sum(val) filter (where d > today - 30), 0),
    'orders_month_paid',       count(*) filter (where d > today - 30)
  ) into r from paid;

  select jsonb_build_object(
    'orders_total',      count(*),
    'orders_today',      count(*) filter (where (created_at at time zone tz)::date = today),
    'awaiting_payment',  count(*) filter (where payment_status = 'unpaid' and fulfilment_status <> 'cancelled'),
    'to_fulfil',         count(*) filter (where payment_status = 'paid' and fulfilment_status in ('placed','confirmed','preparing')),
    'out_for_delivery',  count(*) filter (where fulfilment_status = 'out_for_delivery'),
    'needs_rider',       count(*) filter (where payment_status = 'paid' and rider_id is null and fulfilment_status in ('placed','confirmed','preparing')),
    'refunds_due',       count(*) filter (where payment_status = 'refund_due'),
    'refunds_due_kobo',  coalesce(sum(amount_due_kobo) filter (where payment_status = 'refund_due'), 0)
  ) into x from public.orders;
  r := r || x;

  r := r || jsonb_build_object(
    'customers',        (select count(*) from public.profiles),
    'pending_sellers',  (select count(*) from public.seller_accounts where status = 'pending'),
    'products_active',  (select count(*) from public.products where status = 'active'),
    'low_stock',        (select count(*) from public.products where status = 'active' and stock > 0 and stock < 5),
    'out_of_stock',     (select count(*) from public.products where status = 'active' and stock = 0),
    'owed_to_sellers_kobo', (select coalesce(sum(available_kobo), 0) from public.seller_balances()),
    'commission_earned_kobo', (
      select coalesce(sum(i.commission_kobo), 0)
      from public.order_items i join public.orders o on o.id = i.order_id
      where o.payment_status = 'paid' and o.fulfilment_status = 'delivered'),
    'wallet_credit_outstanding_kobo', (select coalesce(sum(amount_kobo), 0) from public.wallet_ledger),
    -- Integrity checks: both should always be 0.
    'check_paid_without_payment', (
      select count(*) from public.orders o
      where o.payment_status in ('paid','refund_due','refunded') and o.amount_due_kobo > 0
        and not exists (select 1 from public.payments p where p.order_id = o.id and p.status in ('success','refund_due','refunded'))),
    'check_unmatched_payments', (select count(*) from public.payments where order_id is null)
  );
  return r;
end
$function$;

revoke all on function public.admin_dashboard_stats() from public, anon;
grant execute on function public.admin_dashboard_stats() to authenticated, service_role;
