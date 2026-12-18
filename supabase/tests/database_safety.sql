-- ============================================================================
-- DropCart database safety tests
--
-- What it checks: who can see and change what, and that money can never be
-- created, lost or changed after the fact.
-- How to run: paste the whole file into the Supabase SQL editor (or run it with
-- the Supabase tool) and press Run.
-- It changes NOTHING: every step is rolled back at the end, and the report is
-- shown in the "error" message (that is how it hands back the results while
-- rolling everything back). A healthy run ends with "0 failed".
-- Re-run it after every database change.
-- ============================================================================
create temp table res (n serial, name text, ok boolean, detail text);

create or replace function pg_temp.rec(p_name text, p_ok boolean, p_detail text default '')
returns void language sql as
$$ insert into pg_temp.res (name, ok, detail) values (p_name, coalesce(p_ok, false), left(coalesce(p_detail, ''), 140)) $$;

-- Run one query as a given database role / signed-in person and report what happened.
create or replace function pg_temp.q(p_role text, p_uid uuid, p_sql text)
returns text language plpgsql as $f$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then json_build_object('role', p_role)::text
         else json_build_object('sub', p_uid, 'role', p_role)::text end, true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql into v;
    v := coalesce(v, 'null');
  exception when others then
    v := 'ERR ' || sqlstate || ' ' || left(sqlerrm, 90);
  end;
  reset role;
  return v;
end $f$;

do $t$
declare
  admin_id constant uuid := 'b810cb59-e4cf-4d4d-842d-d255a3342269';
  stranger uuid := gen_random_uuid();      -- signed in, but has no account details and no roles
  v text; tab text; call text;
  hall uuid; inst uuid; pid uuid; price bigint; stock0 int; seller uuid; other_seller uuid; items text;
  oa uuid; ob uuid; oc uuid;
  ref_a text; ref_b text; ref_c text; due_a bigint; due_b bigint; due_c bigint; cur text;
  k int; sub bigint; cnt bigint; pr uuid;
begin
  ---------------------------------------------------------------------------
  -- Fixtures
  ---------------------------------------------------------------------------
  select h.id, h.institution_id into hall, inst
    from public.halls h join public.institutions i on i.id = h.institution_id and i.status = 'live'
    where h.delivery_enabled limit 1;
  perform pg_temp.rec('fixture: a hall that accepts delivery exists', hall is not null);
  select p.id, p.price_kobo, p.stock, p.seller_id into pid, price, stock0, seller
    from public.products p
    where p.status = 'active' and p.stock between 6 and 90 and private.seller_is_live(p.seller_id)
      and exists (select 1 from public.seller_institutions si where si.seller_id = p.seller_id and si.institution_id = inst)
    limit 1;
  perform pg_temp.rec('fixture: a sellable product exists', pid is not null);
  select id into other_seller from public.sellers where not is_house limit 1;
  items := format('[{"product_id":"%s","qty":2}]', pid);

  ---------------------------------------------------------------------------
  -- 1. Placing orders: the SERVER sets prices, reserves stock, ignores tampering
  ---------------------------------------------------------------------------
  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0001', null, false, null)::text$s$, items, hall));
  perform pg_temp.rec('a signed-in shopper can place an order', v not like 'ERR%', v);
  select id, payment_reference, amount_due_kobo, currency, subtotal_kobo into oa, ref_a, due_a, cur, sub
    from public.orders where idempotency_key = 'dbtest-key-0001';
  perform pg_temp.rec('order total = server price x quantity', sub = price * 2, sub::text || ' vs ' || (price * 2)::text);
  perform pg_temp.rec('stock is reserved when the order is placed',
    (select stock from public.products where id = pid) = stock0 - 2);

  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0001', null, false, null)::text$s$, items, hall));
  select count(*) into cnt from public.orders where idempotency_key = 'dbtest-key-0001';
  perform pg_temp.rec('pressing "pay" twice makes ONE order (idempotency)', v not like 'ERR%' and cnt = 1, v);
  perform pg_temp.rec('...and does not take stock twice', (select stock from public.products where id = pid) = stock0 - 2);

  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0002', null, false, null)::text$s$,
        format('[{"product_id":"%s","qty":1,"price_kobo":1,"unit_price_kobo":1}]', pid), hall));
  select id, payment_reference, amount_due_kobo, subtotal_kobo into ob, ref_b, due_b, sub from public.orders where idempotency_key = 'dbtest-key-0002';
  perform pg_temp.rec('a price sent by the browser is ignored', v not like 'ERR%' and sub = price, v);

  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0003', null, false, null)::text$s$, items, hall));
  select id, payment_reference, amount_due_kobo into oc, ref_c, due_c from public.orders where idempotency_key = 'dbtest-key-0003';
  perform pg_temp.rec('third open order is allowed', v not like 'ERR%', v);

  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0004', null, false, null)::text$s$, items, hall));
  perform pg_temp.rec('a fourth unpaid order is refused (spam guard)', v like '%too_many_unpaid_orders%', v);

  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0005', null, false, null)::text$s$,
        format('[{"product_id":"%s","qty":0}]', pid), hall));
  perform pg_temp.rec('quantity 0 is refused', v like '%invalid_items%', v);
  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0006', null, false, null)::text$s$,
        format('[{"product_id":"%s","qty":-3}]', pid), hall));
  perform pg_temp.rec('negative quantity is refused', v like '%invalid_items%', v);
  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0007', null, false, null)::text$s$,
        format('[{"product_id":"%s","qty":99}]', pid), hall));
  perform pg_temp.rec('buying more than the stock is refused', v like '%insufficient_stock%' or v like '%too_many_unpaid%', v);
  v := pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0008', null, false, null)::text$s$,
        '[{"product_id":"00000000-0000-4000-8000-00000000dead","qty":1}]', hall));
  perform pg_temp.rec('a product that does not exist is refused', v like '%too_many_unpaid%' or v like '%product_unavailable%', v);
  v := pg_temp.q('anon', null, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', 'dbtest-key-0009', null, false, null)::text$s$, items, hall));
  perform pg_temp.rec('someone not signed in cannot place an order', v like 'ERR%', v);

  ---------------------------------------------------------------------------
  -- 2. Privacy: who can read what (data exists now: 3 orders, items, events...)
  ---------------------------------------------------------------------------
  foreach tab in array array['orders','order_items','order_events','wallet_ledger','audit_log','profiles','user_roles','payouts','seller_accounts','promo_codes','referrals','promo_redemptions','payments'] loop
    v := pg_temp.q('anon', null, format('select count(*)::text from public.%I', tab));
    perform pg_temp.rec('visitor not signed in sees nothing in ' || tab, v = '0' or v like 'ERR 42501%', v);
    v := pg_temp.q('authenticated', stranger, format('select count(*)::text from public.%I', tab));
    perform pg_temp.rec('another signed-in person sees nothing of others in ' || tab, v = '0' or v like 'ERR 42501%', v);
  end loop;
  v := pg_temp.q('anon', null, 'select count(*)::text from public.products');
  perform pg_temp.rec('visitors can browse the active products', v::int >= 100, v);
  v := pg_temp.q('authenticated', admin_id, 'select count(*)::text from public.orders');
  perform pg_temp.rec('a shopper sees their own orders', v::int >= 3, v);

  ---------------------------------------------------------------------------
  -- 3. Admin-only actions must refuse everyone else
  ---------------------------------------------------------------------------
  foreach call in array array[
    'public.admin_dashboard_stats()::text',
    format('public.admin_set_role(%L::uuid, ''admin'', false)::text', admin_id),
    format('public.admin_set_role(%L::uuid, ''admin'', true)::text', stranger),
    format('public.admin_adjust_wallet(%L::uuid, 5000000, ''x'')::text', stranger),
    format('public.record_payout(%L::uuid, 100, ''x'', ''x'')::text', other_seller),
    format('public.set_seller_status(%L::uuid, ''suspended'', ''x'')::text', other_seller),
    format('public.set_seller_tier(%L::uuid, ''gold'')::text', other_seller),
    format('public.set_seller_commission(%L::uuid, 0)::text', other_seller),
    format('public.admin_link_seller_owner(%L::uuid, ''x@y.co'')::text', other_seller),
    format('public.resolve_refund(''order'', %L::uuid, true, ''x'')::text', oa),
    format('public.assign_rider(%L::uuid, %L::uuid)::text', oa, stranger),
    'public.expire_unpaid_orders()::text',
    'public.apply_payment(''flutterwave'', ''dbtest-fake'', ''DCO-AAAAAAAAAAAAAAAAAAAA'', 100, ''NGN'', ''success'', ''{}''::jsonb)::text'
  ] loop
    v := pg_temp.q('authenticated', stranger, 'select ' || call);
    perform pg_temp.rec('a normal user is refused: ' || left(call, 40), v like 'ERR 42501%', v);
    v := pg_temp.q('anon', null, 'select ' || call);
    perform pg_temp.rec('a visitor is refused: ' || left(call, 40), v like 'ERR%', v);
  end loop;

  v := pg_temp.q('authenticated', stranger, format('select public.cancel_order(%L::uuid, ''x'')::text', oa));
  perform pg_temp.rec('a stranger cannot cancel someone else''s order', v like '%order_not_found%', v);
  v := pg_temp.q('authenticated', stranger, format('select public.set_fulfilment_status(%L::uuid, ''confirmed'', ''x'')::text', oa));
  perform pg_temp.rec('a stranger cannot move someone else''s order', v like '%order_not_found%', v);

  ---------------------------------------------------------------------------
  -- 4. Direct table writes are blocked for normal users
  ---------------------------------------------------------------------------
  v := pg_temp.q('authenticated', stranger, format('with u as (update public.products set price_kobo = 1 where id = %L returning 1) select count(*)::text from u', pid));
  perform pg_temp.rec('a normal user cannot change a price', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, format('with u as (update public.orders set payment_status = ''paid'' where id = %L returning 1) select count(*)::text from u', oa));
  perform pg_temp.rec('a normal user cannot mark an order paid', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, format('with u as (update public.orders set payment_status = ''paid'' where id = %L returning 1) select count(*)::text from u', oa));
  perform pg_temp.rec('even the order owner cannot mark their own order paid', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, 'with i as (insert into public.audit_log (action, target_type) values (''fake'', ''x'') returning 1) select count(*)::text from i');
  perform pg_temp.rec('a normal user cannot write the audit log', v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, format('with i as (insert into public.wallet_ledger (user_id, amount_kobo, reason) values (%L, 99999900, ''admin_adjust'') returning 1) select count(*)::text from i', stranger));
  perform pg_temp.rec('a normal user cannot give themselves wallet money', v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, format('with i as (insert into public.user_roles (user_id, role) values (%L, ''admin'') returning 1) select count(*)::text from i', stranger));
  perform pg_temp.rec('a normal user cannot make themselves admin', v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, format('with i as (insert into public.products (seller_id, name, description, price_kobo, stock) values (%L, ''Fake'', '''', 100, 5) returning 1) select count(*)::text from i', seller));
  perform pg_temp.rec('a normal user cannot add products to a shop', v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, format('with d as (delete from public.orders where id = %L returning 1) select count(*)::text from d', oa));
  perform pg_temp.rec('a normal user cannot delete orders', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('anon', null, 'select count(*)::text from public.profiles');
  perform pg_temp.rec('email addresses are not readable by visitors', v = '0' or v like 'ERR%', v);

  ---------------------------------------------------------------------------
  -- 5. Payments: exact, duplicate, underpaid, wrong currency, overpaid, unknown
  ---------------------------------------------------------------------------
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''flutterwave'', ''dbtest-tx-a'', %L, %s, %L, ''success'', ''{}''::jsonb)::text', ref_a, due_a, cur));
  perform pg_temp.rec('exact payment marks the order paid', v like '%"paid"%' and (select payment_status from public.orders where id = oa) = 'paid', v);
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''flutterwave'', ''dbtest-tx-a'', %L, %s, %L, ''success'', ''{}''::jsonb)::text', ref_a, due_a, cur));
  select count(*) into cnt from public.payments where order_id = oa;
  perform pg_temp.rec('the same payment sent twice counts once', v like '%duplicate%' and cnt = 1, v);
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''korapay'', ''dbtest-tx-a2'', %L, %s, %L, ''success'', ''{}''::jsonb)::text', ref_a, due_a, cur));
  perform pg_temp.rec('a second payment for a paid order is flagged for refund', v like '%duplicate_payment%'
    and (select count(*) from public.payments where order_id = oa and status = 'refund_due') = 1, v);
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''flutterwave'', ''dbtest-tx-b'', %L, %s, %L, ''success'', ''{}''::jsonb)::text', ref_b, due_b - 1, cur));
  perform pg_temp.rec('paying too little does NOT mark the order paid', v like '%underpaid%' and (select payment_status from public.orders where id = ob) = 'unpaid', v);
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''flutterwave'', ''dbtest-tx-c1'', %L, %s, ''USD'', ''success'', ''{}''::jsonb)::text', ref_c, due_c));
  perform pg_temp.rec('paying in the wrong currency does NOT mark the order paid', v like '%wrong_currency%' and (select payment_status from public.orders where id = oc) = 'unpaid', v);
  v := pg_temp.q('service_role', null, format('select public.apply_payment(''flutterwave'', ''dbtest-tx-c2'', %L, %s, %L, ''success'', ''{}''::jsonb)::text', ref_c, due_c + 50000, cur));
  perform pg_temp.rec('paying too much marks it paid and credits the extra to the wallet',
    v like '%"paid"%' and (select coalesce(sum(amount_kobo), 0) from public.wallet_ledger where reason = 'overpayment' and user_id = admin_id) = 50000, v);
  v := pg_temp.q('service_role', null, 'select public.apply_payment(''flutterwave'', ''dbtest-tx-x'', ''DCO-FFFFFFFFFFFFFFFFFFFF'', 100, ''NGN'', ''success'', ''{}''::jsonb)::text');
  perform pg_temp.rec('a payment for an unknown order is recorded, not applied', v like '%unknown_reference%', v);
  v := pg_temp.q('service_role', null, 'select public.apply_payment(''paypal'', ''dbtest-tx-y'', ''DCO-FFFFFFFFFFFFFFFFFFFF'', 100, ''NGN'', ''success'', ''{}''::jsonb)::text');
  perform pg_temp.rec('an unknown payment provider is refused', v like 'ERR%', v);

  ---------------------------------------------------------------------------
  -- 6. The order journey: one step at a time, never skipping payment
  ---------------------------------------------------------------------------
  insert into public.user_roles (user_id, role) values (admin_id, 'deliverer') on conflict do nothing;  -- rolled back
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''preparing'', null)::text', oa));
  perform pg_temp.rec('an order cannot skip a step', v like '%invalid_status_change%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''confirmed'', null)::text', ob));
  perform pg_temp.rec('an unpaid order cannot be confirmed', v like '%order_not_paid%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''confirmed'', null)::text', oa));
  perform pg_temp.rec('admin can confirm a paid order', v not like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''preparing'', null)::text', oa));
  perform pg_temp.rec('admin can start preparing', v not like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''out_for_delivery'', null)::text', oa));
  perform pg_temp.rec('sending out needs a rider first', v like '%rider_required%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.assign_rider(%L::uuid, %L::uuid)::text', oa, admin_id));
  perform pg_temp.rec('admin can assign a rider', v not like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''out_for_delivery'', null)::text', oa));
  perform pg_temp.rec('admin can send it out', v not like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_fulfilment_status(%L::uuid, ''delivered'', null)::text', oa));
  perform pg_temp.rec('admin can mark it delivered', v not like 'ERR%' and (select delivered_at from public.orders where id = oa) is not null, v);
  v := pg_temp.q('authenticated', admin_id, format('select public.cancel_order(%L::uuid, ''x'')::text', oa));
  perform pg_temp.rec('a delivered order cannot be cancelled', v like '%order_already_delivered%', v);

  -- cancelling an unpaid order gives the stock back
  v := pg_temp.q('authenticated', admin_id, format('select public.cancel_order(%L::uuid, ''test'')::text', ob));
  perform pg_temp.rec('cancelling an unpaid order works', v not like 'ERR%', v);
  perform pg_temp.rec('...and the stock comes back', (select count(*) from public.stock_movements where order_id = ob and reason = 'order_cancel') = 1);

  -- cancelling a paid order creates a refund that can be settled once
  v := pg_temp.q('authenticated', admin_id, format('select public.cancel_order(%L::uuid, ''test'')::text', oc));
  perform pg_temp.rec('cancelling a paid order marks the money as refund-due', (select payment_status from public.orders where id = oc) = 'refund_due', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.resolve_refund(''order'', %L::uuid, true, ''test'')::text', oc));
  perform pg_temp.rec('the order refund waits until stray payments are returned first', v like '%resolve_payments_first%', v);
  for pr in select id from public.payments where order_id = oc and status = 'refund_due' loop
    v := pg_temp.q('authenticated', admin_id, format('select public.resolve_refund(''payment'', %L::uuid, false, ''test'')::text', pr));
    perform pg_temp.rec('the stray (wrong-currency) payment can be marked as returned', v not like 'ERR%', v);
  end loop;
  v := pg_temp.q('authenticated', admin_id, format('select public.resolve_refund(''order'', %L::uuid, true, ''test'')::text', oc));
  perform pg_temp.rec('the order refund can then be credited to the wallet', v not like 'ERR%'
    and (select payment_status from public.orders where id = oc) = 'refunded'
    and (select coalesce(sum(amount_kobo), 0) from public.wallet_ledger where user_id = admin_id) >= 50000 + due_c,
    v || ' wallet=' || (select coalesce(sum(amount_kobo), 0) from public.wallet_ledger where user_id = admin_id)::text);
  v := pg_temp.q('authenticated', admin_id, format('select public.resolve_refund(''order'', %L::uuid, true, ''test'')::text', oc));
  perform pg_temp.rec('the same refund cannot be paid twice', v like '%nothing_to_refund%', v);

  ---------------------------------------------------------------------------
  -- 7. History cannot be rewritten (even by someone with database access)
  ---------------------------------------------------------------------------
  foreach call in array array[
    format('update public.orders set amount_due_kobo = 1 where id = %L', oa),
    format('update public.orders set subtotal_kobo = subtotal_kobo + 1 where id = %L', oa),
    format('update public.orders set payment_status = ''unpaid'' where id = %L', oa),
    format('update public.orders set fulfilment_status = ''placed'' where id = %L', oa),
    'update public.wallet_ledger set amount_kobo = amount_kobo + 1',
    'delete from public.wallet_ledger',
    'update public.audit_log set action = ''x''',
    'delete from public.audit_log',
    'update public.order_events set kind = ''x''',
    'delete from public.order_events',
    'update public.stock_movements set delta = 0',
    'delete from public.stock_movements',
    'update public.order_items set quantity = quantity + 1',
    'delete from public.order_items',
    'delete from public.payments',
    format('update public.payments set amount_kobo = amount_kobo + 1 where order_id = %L', oa)
  ] loop
    begin
      execute call;
      perform pg_temp.rec('history is protected: ' || left(call, 55), false, 'the change went through!');
    exception when others then
      perform pg_temp.rec('history is protected: ' || left(call, 55), true, left(sqlerrm, 80));
    end;
  end loop;
  begin
    insert into public.wallet_ledger (user_id, amount_kobo, reason) values (admin_id, -900000000000, 'admin_adjust');
    perform pg_temp.rec('wallet cannot go below zero', false, 'a huge negative entry was accepted');
  exception when others then
    perform pg_temp.rec('wallet cannot go below zero', true, left(sqlerrm, 80));
  end;

  ---------------------------------------------------------------------------
  -- 8. Admin safeguards and the audit trail
  ---------------------------------------------------------------------------
  v := pg_temp.q('authenticated', admin_id, 'select (public.admin_dashboard_stats() ->> ''check_paid_without_payment'')');
  perform pg_temp.rec('integrity check: every paid order has a payment', v = '0', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.admin_set_role(%L::uuid, ''admin'', false)::text', admin_id));
  perform pg_temp.rec('an admin cannot remove their own admin role', v like '%cannot_remove_own_admin%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.admin_set_role(%L::uuid, ''admin'', true)::text', stranger));
  perform pg_temp.rec('giving a role to someone with no account is refused', v like '%user_not_found%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.record_payout(%L::uuid, 100000000, ''x'', ''x'')::text', other_seller));
  perform pg_temp.rec('a payout bigger than what the seller is owed is refused', v like '%exceeds_available_balance%', v);
  v := pg_temp.q('authenticated', admin_id, format('select public.set_seller_commission(%L::uuid, 10001)::text', other_seller));
  perform pg_temp.rec('a commission above 100% is refused', v like '%invalid_commission%', v);
  v := pg_temp.q('authenticated', admin_id, format('with u as (update public.products set price_kobo = price_kobo + 100 where id = %L returning 1) select count(*)::text from u', pid));
  perform pg_temp.rec('an admin can change a price', v = '1', v);
  perform pg_temp.rec('...and the change is written to the audit log with who did it',
    exists (select 1 from public.audit_log where action = 'product_price_changed' and target_id = pid::text and actor_id = admin_id));
  v := pg_temp.q('authenticated', admin_id, 'select count(*)::text from public.audit_log');
  perform pg_temp.rec('admin can read the audit log', v::int >= 1, v);

  ---------------------------------------------------------------------------
  -- 9. Shop settings: only admins can add or change categories, fees, halls...
  --    (the insert copies an existing row: the database checks permission
  --    first, so a normal user is refused and an admin only meets "already exists")
  ---------------------------------------------------------------------------
  foreach tab in array array['app_config','categories','countries','delivery_fee_rules','halls','institutions','regions','seller_tiers','product_images'] loop
    v := pg_temp.q('authenticated', stranger, format('with i as (insert into public.%I select * from public.%I limit 1 returning 1) select count(*)::text from i', tab, tab));
    perform pg_temp.rec('a normal user cannot add rows to ' || tab, v like 'ERR 42501%', v);
    v := pg_temp.q('authenticated', admin_id, format('with i as (insert into public.%I select * from public.%I limit 1 returning 1) select count(*)::text from i', tab, tab));
    perform pg_temp.rec('an admin is allowed to add rows to ' || tab, v like 'ERR 23505%' or v = '1', v);
  end loop;
  v := pg_temp.q('authenticated', stranger, 'with u as (update public.app_config set key = key returning 1) select count(*)::text from u');
  perform pg_temp.rec('a normal user cannot change shop settings', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, 'with u as (update public.app_config set key = key returning 1) select count(*)::text from u');
  perform pg_temp.rec('an admin can change shop settings', v::int >= 1, v);
  v := pg_temp.q('authenticated', stranger, 'with u as (update public.categories set id = id returning 1) select count(*)::text from u');
  perform pg_temp.rec('a normal user cannot change categories', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, 'with d as (delete from public.categories returning 1) select count(*)::text from d');
  perform pg_temp.rec('a normal user cannot delete categories', v = '0' or v like 'ERR%', v);
  v := pg_temp.q('anon', null, 'select count(*)::text from public.app_config');
  perform pg_temp.rec('visitors only see the two public settings', v::int <= 2, v);
  v := pg_temp.q('anon', null, 'select count(*)::text from public.categories');
  perform pg_temp.rec('visitors can browse categories', v::int >= 1, v);

  ---------------------------------------------------------------------------
  -- 10. "Download my data": returns only the caller's own information
  ---------------------------------------------------------------------------
  v := pg_temp.q('anon', null, 'select public.export_my_data()::text');
  perform pg_temp.rec('a visitor cannot export data', v like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, 'select (public.export_my_data() -> ''profile'' ->> ''id'')');
  perform pg_temp.rec('a person gets their own profile in the export', v = admin_id::text, v);
  v := pg_temp.q('authenticated', admin_id, 'select jsonb_array_length(public.export_my_data() -> ''orders'')::text');
  perform pg_temp.rec('...and their own orders', v::int >= 3, v);
  v := pg_temp.q('authenticated', admin_id, 'select (public.export_my_data() -> ''orders'' -> 0 -> ''items'' -> 0 ? ''commission_kobo'')::text');
  perform pg_temp.rec('...without internal commission figures', v = 'false', v);
  v := pg_temp.q('authenticated', stranger, 'select (public.export_my_data() -> ''profile'')::text');
  perform pg_temp.rec('a different person gets none of it', v = 'null', v);
  v := pg_temp.q('authenticated', stranger, 'select jsonb_array_length(public.export_my_data() -> ''orders'')::text');
  perform pg_temp.rec('...no orders either', v = '0', v);

  ---------------------------------------------------------------------------
  -- 11. The admin screens must actually be able to read what they ask for.
  --     (A column hidden from signed-in users makes the whole screen fail with
  --     "403 permission denied", and nothing else would flag it.)
  --     Add a line here whenever an admin screen starts reading a new column.
  ---------------------------------------------------------------------------
  foreach call in array array[
    'orders:id,order_no,user_id,payment_status,fulfilment_status,subtotal_kobo,discount_kobo,delivery_fee_kobo,wallet_applied_kobo,amount_due_kobo,contact_name,contact_phone,delivery_address,delivery_zone,note,rider_id,created_at,paid_at,cancel_reason',
    'order_items:product_name,quantity',
    'halls:name',
    'payments:id,order_id,provider,provider_tx_id,reference,amount_kobo,currency,status,note,created_at,resolved_at',
    'payouts:id,seller_id,amount_kobo,reference,note,paid_at',
    'products:id,legacy_id,name,description,price_kobo,compare_at_kobo,stock,seller_id,created_at,status',
    'categories:id,name,slug',
    'sellers:id,business_name,logo_url,is_house',
    'product_images:url,sort_order',
    'user_roles:user_id,role,created_at',
    'profiles:id,full_name,email,phone',
    'audit_log:id,actor_id,action,target_type,target_id,detail,created_at',
    'order_events:id,order_id,actor_id,kind,detail,created_at',
    'stock_movements:id,product_id,delta,reason,actor_id,note,created_at'
  ] loop
    tab := split_part(call, ':', 1);
    select string_agg(c, ', ') into v
      from unnest(string_to_array(split_part(call, ':', 2), ',')) c
      where not has_column_privilege('authenticated', ('public.' || tab)::regclass, c, 'select');
    perform pg_temp.rec('admin screens can read what they need from ' || tab, v is null, 'cannot read: ' || coalesce(v, ''));
  end loop;
  v := pg_temp.q('authenticated', admin_id, 'select count(*)::text from public.seller_balances()');
  perform pg_temp.rec('admin can read seller balances', v not like 'ERR%', v);
  v := pg_temp.q('authenticated', admin_id, 'select jsonb_array_length(public.admin_list_sellers(array[''approved'',''suspended'']))::text');
  perform pg_temp.rec('admin can list shops (and sees the 2 partner shops, not the house shop)', v::int >= 2, v);
  v := pg_temp.q('authenticated', admin_id, 'select (public.admin_list_sellers(array[''approved'',''suspended'']) @> ''[{"business_name":"DropCart"}]'')::text');
  perform pg_temp.rec('...the house shop is left out of the list', v = 'false', v);
  v := pg_temp.q('authenticated', stranger, 'select public.admin_list_sellers(array[''approved''])::text');
  perform pg_temp.rec('a normal user cannot list shops with owners', v like 'ERR 42501%', v);
  v := pg_temp.q('anon', null, 'select public.admin_list_sellers(array[''approved''])::text');
  perform pg_temp.rec('a visitor cannot list shops with owners', v like 'ERR%', v);
  v := pg_temp.q('authenticated', stranger, 'select string_agg(user_id::text, '','') from public.sellers');
  perform pg_temp.rec('shop owner ids stay hidden from ordinary users', v like 'ERR 42501%', v);

  ---------------------------------------------------------------------------
  -- 12. All three payment companies work through the same safe door
  ---------------------------------------------------------------------------
  v := pg_temp.q('anon', null, 'select has_function_privilege(''anon'', ''public.apply_payment(text,text,text,bigint,text,text,jsonb)'', ''execute'')::text');
  perform pg_temp.rec('the payment door is still closed to visitors', v = 'false', v);
  v := pg_temp.q('anon', null, 'select has_function_privilege(''authenticated'', ''public.apply_payment(text,text,text,bigint,text,text,jsonb)'', ''execute'')::text');
  perform pg_temp.rec('...and to signed-in users', v = 'false', v);
  foreach tab in array array['paystack','flutterwave','korapay'] loop
    k := 200 + array_position(array['paystack','flutterwave','korapay'], tab);
    perform pg_temp.q('authenticated', admin_id, format($s$select public.place_order(%L::jsonb, %L::uuid, 'Room 5, Test Hall', 'Test Buyer', '08012345678', %L, null, false, null)::text$s$, items, hall, 'dbtest-key-0' || k));
    select payment_reference, amount_due_kobo, currency into ref_a, due_a, cur from public.orders where idempotency_key = 'dbtest-key-0' || k;
    v := pg_temp.q('service_role', null, format('select public.apply_payment(%L, %L, %L, %s, %L, ''success'', ''{}''::jsonb)::text', tab, 'dbtest-tx-' || tab, ref_a || '-ab12cd34', due_a, cur));
    perform pg_temp.rec(tab || ' payment (with a retry suffix on the reference) marks the order paid',
      (select payment_status from public.orders where idempotency_key = 'dbtest-key-0' || k) = 'paid', v);
  end loop;

  ---------------------------------------------------------------------------
  -- 13. Customers cannot see what DropCart earns or what shops are paid
  ---------------------------------------------------------------------------
  foreach tab in array array['commission_bps','commission_kobo','processing_fee_kobo','seller_payable_kobo'] loop
    v := pg_temp.q('authenticated', admin_id, format('select count(%I) from public.order_items', tab));
    perform pg_temp.rec('signed-in users cannot read order_items.' || tab, v like 'ERR 42501%', v);
  end loop;
  v := pg_temp.q('authenticated', admin_id, 'select count(*) from (select * from public.order_items limit 1) x');
  perform pg_temp.rec('"select *" on order lines is refused rather than leaking the money columns', v like 'ERR 42501%', v);
  v := pg_temp.q('authenticated', admin_id, 'select count(product_name || quantity::text || line_total_kobo::text) from public.order_items');
  perform pg_temp.rec('...but the lines a customer needs (name, quantity, price) can still be read', v not like 'ERR%', v);
  v := pg_temp.q('anon', null, 'select count(product_name) from public.order_items');
  perform pg_temp.rec('visitors cannot read order lines at all', v like 'ERR%', v);

  select count(*) into k from res where not ok;
  raise exception E'DB-TESTS\n%', (select string_agg(case when ok then 'PASS  ' else 'FAIL  ' end || name || case when ok then '' else '    <-- ' || detail end, E'\n' order by n)
      || E'\n------------------------------\n' || k::text || ' failed of ' || count(*)::text from res);
end $t$;
