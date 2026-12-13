-- DropCart business rules. Every change to money, stock, status or roles goes through one of these functions.
-- All are SECURITY DEFINER with an empty search_path; who may call each one is set in the grants migration.

-- ---------------------------------------------------------------------------------------------
-- Promo helpers
-- ---------------------------------------------------------------------------------------------
-- Returns the discount in kobo, or null if the code cannot be used for this user and subtotal.
create function private.promo_discount(p public.promo_codes, p_user uuid, p_subtotal bigint) returns bigint
language plpgsql stable security definer set search_path = '' as
$$
declare v_discount bigint;
begin
  if not p.is_active then return null; end if;
  if p.starts_at is not null and p.starts_at > now() then return null; end if;
  if p.expires_at is not null and p.expires_at <= now() then return null; end if;
  if p.max_uses is not null and p.used_count >= p.max_uses then return null; end if;
  if p_subtotal < p.min_subtotal_kobo then return null; end if;
  if (select count(*) from public.promo_redemptions r
      where r.promo_id = p.id and r.user_id = p_user and r.released_at is null) >= p.per_user_limit then return null; end if;
  if p.kind = 'percent' then
    v_discount := (p_subtotal * p.value) / 100;
    if p.max_discount_kobo is not null then v_discount := least(v_discount, p.max_discount_kobo); end if;
  else
    v_discount := p.value;
  end if;
  v_discount := least(v_discount, p_subtotal);
  if v_discount <= 0 then return null; end if;
  return v_discount;
end $$;

create function private.order_summary(p_order uuid) returns jsonb
language sql stable security definer set search_path = '' as
$$
  select jsonb_build_object(
    'id', o.id, 'order_no', o.order_no, 'payment_reference', o.payment_reference,
    'payment_status', o.payment_status, 'fulfilment_status', o.fulfilment_status, 'currency', o.currency,
    'subtotal_kobo', o.subtotal_kobo, 'discount_kobo', o.discount_kobo,
    'delivery_fee_kobo', o.delivery_fee_kobo, 'wallet_applied_kobo', o.wallet_applied_kobo,
    'amount_due_kobo', o.amount_due_kobo, 'expires_at', o.expires_at,
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'product_id', i.product_id, 'name', i.product_name, 'qty', i.quantity,
        'unit_price_kobo', i.unit_price_kobo, 'line_total_kobo', i.line_total_kobo) order by i.product_name)
      from public.order_items i where i.order_id = o.id), '[]'::jsonb))
  from public.orders o where o.id = p_order
$$;

create function public.validate_promo(p_code text, p_subtotal_kobo bigint) returns jsonb
language plpgsql stable security definer set search_path = '' as
$$
declare v_promo public.promo_codes; v_discount bigint;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into v_promo from public.promo_codes where code = upper(btrim(coalesce(p_code, '')));
  if found then v_discount := private.promo_discount(v_promo, auth.uid(), greatest(coalesce(p_subtotal_kobo, 0), 0)); end if;
  if v_discount is null then return jsonb_build_object('valid', false); end if;
  return jsonb_build_object('valid', true, 'discount_kobo', v_discount);
end $$;

create function public.wallet_balance() returns bigint
language sql stable security definer set search_path = '' as
$$ select coalesce(sum(amount_kobo), 0)::bigint from public.wallet_ledger where user_id = auth.uid() $$;

-- ---------------------------------------------------------------------------------------------
-- Placing an order. The browser sends WHAT it wants; the database decides every price.
-- p_items: [{"product_id": "<uuid>", "qty": 2}, ...]
-- ---------------------------------------------------------------------------------------------
create function public.place_order(
  p_items jsonb, p_hall_id uuid, p_address text, p_contact_name text, p_contact_phone text,
  p_idempotency_key text, p_promo_code text default null, p_use_wallet boolean default false, p_note text default null
) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare
  v_uid uuid := auth.uid();
  v_existing uuid;
  v_hall public.halls%rowtype;
  v_inst public.institutions%rowtype;
  v_currency text;
  v_proc_bps bigint;
  v_pf bigint;
  v_inst_rules boolean;
  v_el jsonb;
  r record;
  l jsonb;
  v_prod record;
  v_lines jsonb := '[]'::jsonb;
  v_subtotal bigint := 0;
  v_line_total bigint;
  v_bps int;
  v_commission bigint;
  v_promo public.promo_codes%rowtype;
  v_promo_id uuid;
  v_discount bigint := 0;
  v_net bigint;
  v_fee bigint;
  v_grand bigint;
  v_wallet bigint := 0;
  v_balance bigint;
  v_due bigint;
  v_order_id uuid := gen_random_uuid();
  v_order_no text;
  v_ref text;
  v_paid boolean;
  v_expires timestamptz;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 100 then
    raise exception 'invalid_idempotency_key';
  end if;

  -- Same key twice (double tap, retry after a bad network) returns the same order.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || ':' || p_idempotency_key, 0));
  select id into v_existing from public.orders where user_id = v_uid and idempotency_key = p_idempotency_key;
  if found then return private.order_summary(v_existing); end if;

  -- Stops one account from reserving the whole shop with unpaid orders.
  if (select count(*) from public.orders where user_id = v_uid and payment_status = 'unpaid' and fulfilment_status = 'placed')
       >= private.config_int('max_unpaid_orders', 3) then
    raise exception 'too_many_unpaid_orders';
  end if;

  p_address := btrim(coalesce(p_address, ''));
  p_contact_name := btrim(coalesce(p_contact_name, ''));
  p_contact_phone := btrim(coalesce(p_contact_phone, ''));
  if char_length(p_address) not between 3 and 300 then raise exception 'invalid_address'; end if;
  if char_length(p_contact_name) not between 2 and 100 then raise exception 'invalid_contact_name'; end if;
  if p_contact_phone !~ '^[0-9+][0-9 ()+-]{6,19}$' then raise exception 'invalid_contact_phone'; end if;

  select * into v_hall from public.halls where id = p_hall_id and delivery_enabled;
  if not found then raise exception 'delivery_unavailable'; end if;
  select i.* into v_inst from public.institutions i where i.id = v_hall.institution_id and i.status = 'live';
  if not found then raise exception 'delivery_unavailable'; end if;
  select c.currency into v_currency from public.regions rg join public.countries c on c.code = rg.country_code
   where rg.id = v_inst.region_id and c.is_active;
  if not found then raise exception 'delivery_unavailable'; end if;
  v_proc_bps := private.config_int('processing_fee_bps', 0);

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'invalid_items';
  end if;
  for v_el in select * from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_el) <> 'object'
       or not coalesce((v_el ->> 'product_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', false)
       or not coalesce((v_el ->> 'qty') ~ '^[0-9]{1,2}$', false)
       or (v_el ->> 'qty')::int < 1 then
      raise exception 'invalid_items';
    end if;
  end loop;

  -- Lock each product (always in id order, so two shoppers can never deadlock), read the real price, check stock.
  for r in
    select (e ->> 'product_id')::uuid as pid, sum((e ->> 'qty')::int)::int as qty
    from jsonb_array_elements(p_items) e group by 1 order by 1
  loop
    if r.qty > 99 then raise exception 'invalid_items'; end if;
    select p.id, p.name, p.price_kobo, p.stock, p.status, p.seller_id, p.category_id into v_prod
    from public.products p where p.id = r.pid for update;
    if not found or v_prod.status <> 'active' or not private.seller_is_live(v_prod.seller_id)
       or not exists (select 1 from public.seller_institutions si
                      where si.seller_id = v_prod.seller_id and si.institution_id = v_hall.institution_id) then
      raise exception 'product_unavailable' using detail = r.pid::text;
    end if;
    if v_prod.stock < r.qty then raise exception 'insufficient_stock' using detail = r.pid::text; end if;
    v_line_total := v_prod.price_kobo * r.qty;
    v_bps := private.seller_commission_bps(v_prod.seller_id, v_prod.category_id);
    v_commission := (v_line_total * v_bps + 5000) / 10000;
    v_pf := case when v_bps >= 10000 then 0
                 else least((v_line_total * v_proc_bps + 5000) / 10000, v_line_total - v_commission) end;
    v_subtotal := v_subtotal + v_line_total;
    v_lines := v_lines || jsonb_build_object('product_id', v_prod.id, 'seller_id', v_prod.seller_id, 'name', v_prod.name,
                 'unit', v_prod.price_kobo, 'qty', r.qty, 'bps', v_bps, 'commission', v_commission, 'pf', v_pf);
  end loop;

  if p_promo_code is not null and btrim(p_promo_code) <> '' then
    select * into v_promo from public.promo_codes where code = upper(btrim(p_promo_code)) for update;
    if found then v_discount := private.promo_discount(v_promo, v_uid, v_subtotal); end if;
    if not found or v_discount is null then raise exception 'invalid_promo'; end if;
    v_promo_id := v_promo.id;
  end if;

  v_net := v_subtotal - v_discount;
  if v_net < private.config_int('min_order_kobo', 0) then raise exception 'below_minimum_order'; end if;

  -- Steps set for this institution win; otherwise the default steps (institution_id null) apply.
  v_inst_rules := exists (select 1 from public.delivery_fee_rules
                          where institution_id = v_hall.institution_id and zone = v_hall.zone and is_active);
  select fee_kobo into v_fee from public.delivery_fee_rules
  where zone = v_hall.zone and is_active and min_subtotal_kobo <= v_net
    and institution_id is not distinct from (case when v_inst_rules then v_hall.institution_id end)
  order by min_subtotal_kobo desc limit 1;
  if not found then raise exception 'delivery_unavailable'; end if;

  v_grand := v_net + v_fee;
  if p_use_wallet then
    perform 1 from public.profiles where id = v_uid for update;          -- one wallet spend at a time per person
    select coalesce(sum(amount_kobo), 0) into v_balance from public.wallet_ledger where user_id = v_uid;
    v_wallet := least(greatest(v_balance, 0), v_grand);
  end if;
  v_due := v_grand - v_wallet;
  v_paid := (v_due = 0);
  v_expires := case when v_paid then null else now() + make_interval(mins => private.config_int('order_expiry_minutes', 30)::int) end;
  v_ref := 'DCO-' || upper(substr(replace(v_order_id::text, '-', ''), 1, 20));
  loop
    v_order_no := 'DC-' || private.gen_code(6);
    exit when not exists (select 1 from public.orders where order_no = v_order_no);
  end loop;

  insert into public.orders (id, order_no, user_id, idempotency_key, payment_status, payment_reference,
    subtotal_kobo, discount_kobo, delivery_fee_kobo, wallet_applied_kobo, amount_due_kobo, promo_id, currency, institution_id,
    hall_id, delivery_zone, delivery_address, contact_name, contact_phone, note, expires_at, paid_at)
  values (v_order_id, v_order_no, v_uid, p_idempotency_key, case when v_paid then 'paid' else 'unpaid' end, v_ref,
    v_subtotal, v_discount, v_fee, v_wallet, v_due, v_promo_id, v_currency, v_hall.institution_id,
    v_hall.id, v_hall.zone, p_address, p_contact_name, p_contact_phone, left(btrim(coalesce(p_note, '')), 300), v_expires,
    case when v_paid then now() end);

  for l in select * from jsonb_array_elements(v_lines) loop
    insert into public.order_items (order_id, product_id, seller_id, product_name, unit_price_kobo, quantity,
                                    commission_bps, commission_kobo, processing_fee_kobo, seller_payable_kobo)
    values (v_order_id, (l ->> 'product_id')::uuid, (l ->> 'seller_id')::uuid, l ->> 'name', (l ->> 'unit')::bigint,
            (l ->> 'qty')::int, (l ->> 'bps')::int, (l ->> 'commission')::bigint, (l ->> 'pf')::bigint,
            (l ->> 'unit')::bigint * (l ->> 'qty')::int - (l ->> 'commission')::bigint - (l ->> 'pf')::bigint);
    update public.products set stock = stock - (l ->> 'qty')::int where id = (l ->> 'product_id')::uuid;
    insert into public.stock_movements (product_id, delta, reason, order_id, actor_id)
    values ((l ->> 'product_id')::uuid, -(l ->> 'qty')::int, 'order', v_order_id, v_uid);
  end loop;

  if v_wallet > 0 then
    insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id) values (v_uid, -v_wallet, 'order_spend', v_order_id);
  end if;
  if v_promo_id is not null then
    update public.promo_codes set used_count = used_count + 1 where id = v_promo_id;
    insert into public.promo_redemptions (promo_id, user_id, order_id, discount_kobo) values (v_promo_id, v_uid, v_order_id, v_discount);
  end if;

  perform private.log_event(v_order_id, v_uid, 'placed', jsonb_build_object('amount_due_kobo', v_due));
  if v_paid then perform private.log_event(v_order_id, v_uid, 'paid', jsonb_build_object('method', 'wallet')); end if;
  return private.order_summary(v_order_id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Recording a card payment. Called ONLY by our server after it has verified the provider's signature
-- and re-fetched the transaction from the provider. Safe to call any number of times with the same data.
-- p_reference may carry a retry suffix: DCO-<20 hex>[-anything]
-- ---------------------------------------------------------------------------------------------
create function public.apply_payment(
  p_provider text, p_provider_tx_id text, p_reference text, p_amount_kobo bigint,
  p_currency text, p_status text, p_raw jsonb default '{}'::jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare
  v_base text;
  v_order public.orders%rowtype;
  v_pay uuid;
  v_result text;
  v_note text;
begin
  if p_provider not in ('flutterwave', 'korapay') or coalesce(p_provider_tx_id, '') = ''
     or p_status not in ('success', 'failed') or p_amount_kobo is null or p_amount_kobo < 0 then
    raise exception 'invalid_payment_input';
  end if;

  v_base := substr(coalesce(p_reference, ''), 1, 24);
  if v_base !~ '^DCO-[0-9A-F]{20}$' or (char_length(p_reference) > 24 and substr(p_reference, 25, 1) <> '-') then
    v_order := null;
  else
    select * into v_order from public.orders where payment_reference = v_base for update;
    if not found then v_order := null; end if;
  end if;
  if v_order.id is null then
    insert into public.audit_log (actor_id, action, target_type, target_id, detail)
    values (null, 'payment_unknown_reference', 'payment', p_provider || ':' || p_provider_tx_id,
            jsonb_build_object('reference', left(coalesce(p_reference, ''), 80), 'amount_kobo', p_amount_kobo, 'status', p_status));
    return jsonb_build_object('result', 'unknown_reference');
  end if;

  if exists (select 1 from public.payments where provider = p_provider and provider_tx_id = p_provider_tx_id) then
    return jsonb_build_object('result', 'duplicate', 'order_id', v_order.id, 'payment_status', v_order.payment_status);
  end if;

  if p_status = 'failed' then
    v_result := 'failed_recorded';
    insert into public.payments (order_id, provider, provider_tx_id, reference, amount_kobo, currency, status, raw)
    values (v_order.id, p_provider, p_provider_tx_id, p_reference, p_amount_kobo, coalesce(p_currency, 'NGN'), 'failed', coalesce(p_raw, '{}'::jsonb));
    perform private.log_event(v_order.id, null, 'payment_failed', jsonb_build_object('provider', p_provider));

  elsif coalesce(p_currency, '') <> v_order.currency then
    v_result := 'wrong_currency'; v_note := 'wrong_currency';

  elsif v_order.fulfilment_status = 'cancelled' then
    v_result := 'late_payment'; v_note := 'late_payment_after_cancel';
    update public.orders set payment_status = 'refund_due' where id = v_order.id and payment_status = 'unpaid';

  elsif v_order.payment_status <> 'unpaid' then
    v_result := 'duplicate_payment'; v_note := 'duplicate_payment';

  elsif p_amount_kobo < v_order.amount_due_kobo then
    v_result := 'underpaid'; v_note := 'underpaid';

  else
    v_result := 'paid';
  end if;

  if v_result in ('wrong_currency', 'late_payment', 'duplicate_payment', 'underpaid') then
    insert into public.payments (order_id, provider, provider_tx_id, reference, amount_kobo, currency, status, note, raw)
    values (v_order.id, p_provider, p_provider_tx_id, p_reference, p_amount_kobo, coalesce(p_currency, 'NGN'), 'refund_due', v_note, coalesce(p_raw, '{}'::jsonb));
    perform private.log_event(v_order.id, null, v_result, jsonb_build_object('provider', p_provider, 'amount_kobo', p_amount_kobo));

  elsif v_result = 'paid' then
    insert into public.payments (order_id, provider, provider_tx_id, reference, amount_kobo, currency, status, raw)
    values (v_order.id, p_provider, p_provider_tx_id, p_reference, p_amount_kobo, v_order.currency, 'success', coalesce(p_raw, '{}'::jsonb))
    returning id into v_pay;
    update public.orders set payment_status = 'paid', paid_at = now(), expires_at = null where id = v_order.id;
    if p_amount_kobo > v_order.amount_due_kobo then            -- paid too much: the extra goes to their wallet
      insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id, note)
      values (v_order.user_id, p_amount_kobo - v_order.amount_due_kobo, 'overpayment', v_pay, 'extra amount paid');
    end if;
    perform private.log_event(v_order.id, null, 'paid', jsonb_build_object('provider', p_provider, 'amount_kobo', p_amount_kobo));
  end if;

  return jsonb_build_object('result', v_result, 'order_id', v_order.id, 'order_no', v_order.order_no,
    'payment_status', (select payment_status from public.orders where id = v_order.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- Cancelling: puts stock back, returns wallet money, releases the promo, flags card money for refund.
-- ---------------------------------------------------------------------------------------------
create function private.cancel_order_internal(p_order_id uuid, p_actor uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as
$$
declare o public.orders%rowtype; i record;
begin
  select * into o from public.orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if o.fulfilment_status = 'cancelled' then return; end if;
  if o.fulfilment_status = 'delivered' then raise exception 'order_already_delivered'; end if;

  for i in select product_id, quantity from public.order_items where order_id = o.id order by product_id loop
    update public.products set stock = stock + i.quantity where id = i.product_id;
    insert into public.stock_movements (product_id, delta, reason, order_id, actor_id) values (i.product_id, i.quantity, 'order_cancel', o.id, p_actor);
  end loop;

  if o.wallet_applied_kobo > 0 then
    insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id) values (o.user_id, o.wallet_applied_kobo, 'order_refund', o.id);
  end if;

  update public.promo_redemptions set released_at = now() where order_id = o.id and released_at is null;
  if found then update public.promo_codes set used_count = greatest(used_count - 1, 0) where id = o.promo_id; end if;

  update public.orders set
    fulfilment_status = 'cancelled', cancelled_at = now(), cancel_reason = left(coalesce(p_reason, ''), 200), expires_at = null,
    payment_status = case when payment_status = 'paid' then (case when amount_due_kobo > 0 then 'refund_due' else 'refunded' end) else payment_status end
  where id = o.id;
  perform private.log_event(o.id, p_actor, 'cancelled', jsonb_build_object('reason', left(coalesce(p_reason, ''), 200)));
end $$;

create function public.cancel_order(p_order_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare o public.orders%rowtype; v_admin boolean := private.is_admin();
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into o from public.orders where id = p_order_id for update;
  if not found or (o.user_id <> auth.uid() and not v_admin) then raise exception 'order_not_found'; end if;
  if not v_admin and o.fulfilment_status not in ('placed', 'confirmed') then raise exception 'cannot_cancel'; end if;
  perform private.cancel_order_internal(o.id, auth.uid(), coalesce(p_reason, case when v_admin then 'cancelled by admin' else 'cancelled by customer' end));
  if v_admin then perform private.audit('order_cancelled', 'order', o.id::text, jsonb_build_object('reason', p_reason)); end if;
  return private.order_summary(o.id);
end $$;

-- Run every few minutes by a scheduled job (service role only).
create function public.expire_unpaid_orders() returns int
language plpgsql security definer set search_path = '' as
$$
declare r record; n int := 0;
begin
  for r in select id from public.orders
           where payment_status = 'unpaid' and fulfilment_status = 'placed' and expires_at < now()
           order by expires_at limit 200 for update skip locked
  loop
    perform private.cancel_order_internal(r.id, null, 'expired: not paid in time');
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Delivery workflow
-- ---------------------------------------------------------------------------------------------
create function public.assign_rider(p_order_id uuid, p_rider uuid) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare o public.orders%rowtype;
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if not private.has_role(p_rider, 'deliverer') then raise exception 'not_a_rider'; end if;
  select * into o from public.orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if o.payment_status <> 'paid' or o.fulfilment_status in ('delivered', 'cancelled') then raise exception 'order_not_assignable'; end if;
  update public.orders set rider_id = p_rider where id = o.id;
  perform private.log_event(o.id, auth.uid(), 'rider_assigned', jsonb_build_object('rider_id', p_rider));
  perform private.audit('rider_assigned', 'order', o.id::text, jsonb_build_object('rider_id', p_rider));
  return private.order_summary(o.id);
end $$;

create function public.set_fulfilment_status(p_order_id uuid, p_status text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare
  o public.orders%rowtype;
  v_admin boolean := private.is_admin();
  v_ref public.referrals%rowtype;
  v_reward bigint;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into o from public.orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if not v_admin and o.rider_id is distinct from auth.uid() then raise exception 'order_not_found'; end if;

  if not ((o.fulfilment_status = 'placed'           and p_status = 'confirmed')
       or (o.fulfilment_status = 'confirmed'        and p_status = 'preparing')
       or (o.fulfilment_status = 'preparing'        and p_status = 'out_for_delivery')
       or (o.fulfilment_status = 'out_for_delivery' and p_status = 'delivered')) then
    raise exception 'invalid_status_change';
  end if;
  if o.payment_status <> 'paid' then raise exception 'order_not_paid'; end if;
  if not v_admin and p_status not in ('out_for_delivery', 'delivered') then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_status = 'out_for_delivery' and o.rider_id is null then raise exception 'rider_required'; end if;

  update public.orders set fulfilment_status = p_status,
         delivered_at = case when p_status = 'delivered' then now() else delivered_at end
   where id = o.id;
  perform private.log_event(o.id, auth.uid(), 'status:' || p_status, jsonb_build_object('note', left(coalesce(p_note, ''), 200)));

  if p_status = 'delivered' then
    select * into v_ref from public.referrals where referred_id = o.user_id and status = 'pending' for update;
    v_reward := private.config_int('referral_reward_kobo', 0);
    if found and v_reward > 0
       and not exists (select 1 from public.orders x where x.user_id = o.user_id and x.fulfilment_status = 'delivered' and x.id <> o.id) then
      insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id) values (v_ref.referrer_id, v_reward, 'referral_reward', v_ref.id);
      update public.referrals set status = 'rewarded', reward_kobo = v_reward, rewarded_at = now() where id = v_ref.id;
    end if;
  end if;
  return private.order_summary(o.id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Stock
-- ---------------------------------------------------------------------------------------------
create function public.set_stock(p_product_id uuid, p_new_stock int, p_note text default null) returns int
language plpgsql security definer set search_path = '' as
$$
declare p public.products%rowtype; v_admin boolean := private.is_admin();
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_new_stock is null or p_new_stock < 0 or p_new_stock > 100000 then raise exception 'invalid_stock'; end if;
  select * into p from public.products where id = p_product_id for update;
  if not found or (not v_admin and p.seller_id is distinct from private.my_seller_id()) then raise exception 'product_not_found'; end if;
  if not v_admin and not private.seller_is_live(p.seller_id) then raise exception 'seller_not_active'; end if;
  if p_new_stock = p.stock then return p.stock; end if;
  update public.products set stock = p_new_stock where id = p.id;
  insert into public.stock_movements (product_id, delta, reason, actor_id, note)
  values (p.id, p_new_stock - p.stock, case when v_admin then 'admin_adjust' else 'seller_adjust' end, auth.uid(), left(p_note, 200));
  return p_new_stock;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Referrals and wallet
-- ---------------------------------------------------------------------------------------------
create function public.claim_referral(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as
$$
declare v_uid uuid := auth.uid(); v_referrer uuid; v_ref uuid; v_welcome bigint; v_me public.profiles%rowtype;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select id into v_referrer from public.profiles where referral_code = upper(btrim(coalesce(p_code, '')));
  if not found or v_referrer = v_uid then raise exception 'invalid_referral_code'; end if;
  select * into v_me from public.profiles where id = v_uid for update;
  if v_me.referred_by is not null then raise exception 'already_referred'; end if;
  if exists (select 1 from public.orders where user_id = v_uid) then raise exception 'referral_too_late'; end if;
  update public.profiles set referred_by = v_referrer where id = v_uid;
  insert into public.referrals (referrer_id, referred_id) values (v_referrer, v_uid) returning id into v_ref;
  v_welcome := private.config_int('referral_welcome_kobo', 0);
  if v_welcome > 0 then
    insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id) values (v_uid, v_welcome, 'referral_welcome', v_ref);
  end if;
  return jsonb_build_object('ok', true, 'welcome_kobo', v_welcome);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Sellers
-- ---------------------------------------------------------------------------------------------
create function public.register_seller(p_business_name text, p_institution_id uuid, p_description text, p_phone text,
  p_bank_name text default '', p_account_number text default '', p_account_name text default '') returns uuid
language plpgsql security definer set search_path = '' as
$$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if exists (select 1 from public.sellers where user_id = v_uid) then raise exception 'already_registered'; end if;
  p_business_name := btrim(coalesce(p_business_name, ''));
  if char_length(p_business_name) not between 2 and 80 then raise exception 'invalid_business_name'; end if;
  if coalesce(p_phone, '') !~ '^[0-9+][0-9 ()+-]{6,19}$' then raise exception 'invalid_phone'; end if;
  if not exists (select 1 from public.institutions where id = p_institution_id) then raise exception 'invalid_institution'; end if;
  insert into public.sellers (user_id, business_name, description) values (v_uid, p_business_name, left(btrim(coalesce(p_description, '')), 1000)) returning id into v_id;
  insert into public.seller_accounts (seller_id, status, tier, phone, bank_name, account_number, account_name)
  values (v_id, 'pending', 'free', p_phone, left(coalesce(p_bank_name, ''), 80), left(coalesce(p_account_number, ''), 20), left(coalesce(p_account_name, ''), 120));
  insert into public.seller_institutions (seller_id, institution_id) values (v_id, p_institution_id);
  return v_id;
end $$;

create function public.set_seller_status(p_seller_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = '' as
$$
declare v_user uuid;
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_status not in ('approved', 'rejected', 'suspended') then raise exception 'invalid_status'; end if;
  select user_id into v_user from public.sellers where id = p_seller_id and not is_house;
  if not found then raise exception 'seller_not_found'; end if;
  update public.seller_accounts set status = p_status, approved_at = case when p_status = 'approved' then coalesce(approved_at, now()) else approved_at end where seller_id = p_seller_id;
  if p_status = 'approved' then
    insert into public.user_roles (user_id, role) values (v_user, 'seller') on conflict do nothing;
  end if;
  perform private.audit('seller_' || p_status, 'seller', p_seller_id::text, jsonb_build_object('note', p_note));
end $$;

-- One seller's own commission deal (beats the category rate). Pass null to go back to category/default rates.
create function public.set_seller_commission(p_seller_id uuid, p_bps int) returns void
language plpgsql security definer set search_path = '' as
$$
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_bps is not null and p_bps not between 0 and 10000 then raise exception 'invalid_commission'; end if;
  update public.seller_accounts set commission_bps = p_bps where seller_id = p_seller_id;
  if not found then raise exception 'seller_not_found'; end if;
  perform private.audit('seller_commission', 'seller', p_seller_id::text, jsonb_build_object('bps', p_bps));
end $$;

-- Replace the list of institutions a seller (or DropCart's house shop) delivers to.
create function public.admin_set_seller_institutions(p_seller_id uuid, p_institution_ids uuid[]) returns void
language plpgsql security definer set search_path = '' as
$$
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if not exists (select 1 from public.sellers where id = p_seller_id) then raise exception 'seller_not_found'; end if;
  if exists (select 1 from unnest(p_institution_ids) x where not exists (select 1 from public.institutions i where i.id = x)) then
    raise exception 'invalid_institution';
  end if;
  delete from public.seller_institutions where seller_id = p_seller_id;
  insert into public.seller_institutions (seller_id, institution_id) select p_seller_id, x from unnest(p_institution_ids) x group by x;
  perform private.audit('seller_institutions', 'seller', p_seller_id::text, jsonb_build_object('count', coalesce(array_length(p_institution_ids, 1), 0)));
end $$;

create function public.set_seller_tier(p_seller_id uuid, p_tier text) returns void
language plpgsql security definer set search_path = '' as
$$
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if not exists (select 1 from public.seller_tiers where code = p_tier) then raise exception 'invalid_tier'; end if;
  update public.seller_accounts set tier = p_tier where seller_id = p_seller_id;
  if not found then raise exception 'seller_not_found'; end if;
  perform private.audit('seller_tier', 'seller', p_seller_id::text, jsonb_build_object('tier', p_tier));
end $$;

-- What a seller is owed: lines of orders that are paid AND delivered, minus payouts already made.
create function public.seller_balances() returns table (
  seller_id uuid, business_name text, earned_kobo bigint, pending_kobo bigint, paid_out_kobo bigint, available_kobo bigint)
language sql stable security definer set search_path = '' as
$$
  select s.id, s.business_name,
    coalesce(sum(i.seller_payable_kobo) filter (where o.payment_status = 'paid' and o.fulfilment_status = 'delivered'), 0)::bigint,
    coalesce(sum(i.seller_payable_kobo) filter (where o.payment_status = 'paid' and o.fulfilment_status in ('placed','confirmed','preparing','out_for_delivery')), 0)::bigint,
    (select coalesce(sum(amount_kobo), 0) from public.payouts p where p.seller_id = s.id)::bigint,
    (coalesce(sum(i.seller_payable_kobo) filter (where o.payment_status = 'paid' and o.fulfilment_status = 'delivered'), 0)
       - (select coalesce(sum(amount_kobo), 0) from public.payouts p where p.seller_id = s.id))::bigint
  from public.sellers s
  left join public.order_items i on i.seller_id = s.id
  left join public.orders o on o.id = i.order_id
  where not s.is_house and (private.is_admin() or s.user_id = auth.uid())
  group by s.id, s.business_name
$$;

create function public.seller_order_lines(p_limit int default 100, p_offset int default 0) returns table (
  order_no text, ordered_at timestamptz, payment_status text, fulfilment_status text, product_name text,
  quantity int, unit_price_kobo bigint, line_total_kobo bigint, commission_kobo bigint, seller_payable_kobo bigint)
language sql stable security definer set search_path = '' as
$$
  select o.order_no, o.created_at, o.payment_status, o.fulfilment_status, i.product_name, i.quantity,
         i.unit_price_kobo, i.line_total_kobo, i.commission_kobo, i.seller_payable_kobo
  from public.order_items i join public.orders o on o.id = i.order_id
  where i.seller_id = private.my_seller_id() and o.payment_status <> 'unpaid'
  order by o.created_at desc
  limit least(greatest(p_limit, 1), 500) offset greatest(p_offset, 0)
$$;

create function public.record_payout(p_seller_id uuid, p_amount_kobo bigint, p_reference text default '', p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as
$$
declare v_available bigint; v_id uuid;
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_amount_kobo is null or p_amount_kobo <= 0 then raise exception 'invalid_amount'; end if;
  perform 1 from public.sellers where id = p_seller_id and not is_house for update;   -- one payout at a time per seller
  if not found then raise exception 'seller_not_found'; end if;
  select available_kobo into v_available from public.seller_balances() where seller_id = p_seller_id;
  if p_amount_kobo > coalesce(v_available, 0) then raise exception 'exceeds_available_balance'; end if;
  insert into public.payouts (seller_id, amount_kobo, reference, note, paid_by)
  values (p_seller_id, p_amount_kobo, left(coalesce(p_reference, ''), 120), left(p_note, 300), auth.uid()) returning id into v_id;
  perform private.audit('payout', 'seller', p_seller_id::text, jsonb_build_object('amount_kobo', p_amount_kobo, 'payout_id', v_id));
  return v_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Admin tools
-- ---------------------------------------------------------------------------------------------
create function public.admin_set_role(p_user uuid, p_role public.app_role, p_grant boolean) returns void
language plpgsql security definer set search_path = '' as
$$
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'user_not_found'; end if;
  if p_grant then
    insert into public.user_roles (user_id, role) values (p_user, p_role) on conflict do nothing;
  else
    if p_role = 'admin' and p_user = auth.uid() then raise exception 'cannot_remove_own_admin'; end if;
    if p_role = 'user' then raise exception 'cannot_remove_base_role'; end if;
    delete from public.user_roles where user_id = p_user and role = p_role;
  end if;
  perform private.audit('role_' || case when p_grant then 'granted' else 'revoked' end, 'user', p_user::text, jsonb_build_object('role', p_role));
end $$;

create function public.admin_adjust_wallet(p_user uuid, p_amount_kobo bigint, p_note text) returns void
language plpgsql security definer set search_path = '' as
$$
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_amount_kobo is null or p_amount_kobo = 0 or coalesce(btrim(p_note), '') = '' then raise exception 'invalid_adjustment'; end if;
  insert into public.wallet_ledger (user_id, amount_kobo, reason, note, created_by) values (p_user, p_amount_kobo, 'admin_adjust', left(p_note, 200), auth.uid());
  perform private.audit('wallet_adjust', 'user', p_user::text, jsonb_build_object('amount_kobo', p_amount_kobo, 'note', p_note));
end $$;

-- Marks a refund as done (money returned to the card by hand) or turns it into wallet credit.
-- p_kind 'payment': a stray payment (late, duplicate, underpaid, wrong currency)
-- p_kind 'order'  : the card part of a cancelled paid order
create function public.resolve_refund(p_kind text, p_id uuid, p_to_wallet boolean, p_note text default null) returns void
language plpgsql security definer set search_path = '' as
$$
declare pay public.payments%rowtype; o public.orders%rowtype;
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_kind = 'payment' then
    select * into pay from public.payments where id = p_id for update;
    if not found or pay.status <> 'refund_due' then raise exception 'nothing_to_refund'; end if;
    if p_to_wallet and pay.amount_kobo > 0 then
      insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id, note, created_by)
      select user_id, pay.amount_kobo, 'refund_credit', pay.id, left(p_note, 200), auth.uid() from public.orders where id = pay.order_id;
    end if;
    update public.payments set status = 'refunded', resolved_at = now(), note = coalesce(note, '') || ' | ' || left(coalesce(p_note, case when p_to_wallet then 'credited to wallet' else 'refunded to card' end), 200) where id = pay.id;
    perform private.audit('refund_resolved', 'payment', pay.id::text, jsonb_build_object('to_wallet', p_to_wallet, 'amount_kobo', pay.amount_kobo));
  elsif p_kind = 'order' then
    select * into o from public.orders where id = p_id for update;
    if not found or o.payment_status <> 'refund_due' then raise exception 'nothing_to_refund'; end if;
    if exists (select 1 from public.payments where order_id = o.id and status = 'refund_due') then raise exception 'resolve_payments_first'; end if;
    -- Only credit if card money for this order was really received (a late payment was handled as its own payment row).
    if p_to_wallet and o.amount_due_kobo > 0
       and exists (select 1 from public.payments where order_id = o.id and status = 'success') then
      insert into public.wallet_ledger (user_id, amount_kobo, reason, ref_id, note, created_by)
      values (o.user_id, o.amount_due_kobo, 'refund_credit', o.id, left(p_note, 200), auth.uid());
    end if;
    update public.orders set payment_status = 'refunded' where id = o.id;
    perform private.log_event(o.id, auth.uid(), 'refunded', jsonb_build_object('to_wallet', p_to_wallet));
    perform private.audit('refund_resolved', 'order', o.id::text, jsonb_build_object('to_wallet', p_to_wallet, 'amount_kobo', o.amount_due_kobo));
  else
    raise exception 'invalid_kind';
  end if;
end $$;
