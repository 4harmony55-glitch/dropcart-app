-- Who may see and do what. Default stance: nobody, then open exactly what is needed.
-- Browsers talk to the database as role `anon` (not signed in) or `authenticated` (signed in).
-- Only our server (role service_role) may record payments or run the expiry job.

-- 1. Take back the blanket access Supabase gives every new object.
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from anon, authenticated;
alter default privileges revoke execute on functions from public;

revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on all functions in schema public  from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;

-- 2. Switch on row security everywhere.
do $$ declare t text; begin
  foreach t in array array['app_config','categories','countries','regions','institutions','seller_institutions','halls','delivery_fee_rules','seller_tiers','profiles','user_roles','sellers','seller_accounts',
    'products','product_images','stock_movements','promo_codes','orders','order_items','promo_redemptions','payments','order_events',
    'wallet_ledger','referrals','reviews','payouts','audit_log']
  loop execute format('alter table public.%I enable row level security', t); end loop;
end $$;

-- 3. What the browser may call inside the database.
grant execute on function private.is_admin(), private.my_seller_id(), private.seller_is_live(uuid) to anon, authenticated;
grant execute on function private.can_review(uuid, uuid) to authenticated;
grant execute on function private.has_role(uuid, public.app_role) to authenticated;   -- used by policies only; schema is not exposed to the API

-- 4. Reference data: everyone reads, admins change.
grant select on public.categories, public.countries, public.regions, public.institutions, public.halls, public.delivery_fee_rules, public.seller_tiers to anon, authenticated;
grant insert, update, delete on public.categories, public.countries, public.regions, public.institutions, public.halls, public.delivery_fee_rules, public.seller_tiers to authenticated;
grant select on public.app_config to anon, authenticated;
grant insert, update, delete on public.app_config to authenticated;

create policy read_all on public.categories for select to anon, authenticated using (true);
create policy read_all on public.halls for select to anon, authenticated using (true);
create policy read_all on public.countries for select to anon, authenticated using (true);
create policy read_all on public.regions for select to anon, authenticated using (true);
create policy read_all on public.institutions for select to anon, authenticated using (true);
create policy admin_write on public.countries for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_write on public.regions for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_write on public.institutions for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy read_all on public.delivery_fee_rules for select to anon, authenticated using (true);
create policy read_all on public.seller_tiers for select to anon, authenticated using (true);
create policy admin_write on public.categories for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_write on public.halls for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_write on public.delivery_fee_rules for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_write on public.seller_tiers for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy read_public_keys on public.app_config for select to anon, authenticated
  using (key in ('order_expiry_minutes', 'min_order_kobo') or (select private.is_admin()));
create policy admin_write on public.app_config for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

-- 5. People.
grant select on public.profiles to authenticated;
grant update (full_name, phone, institution_id, hall_id, marketing_opt_in) on public.profiles to authenticated;   -- NOT referral code, not who referred them
create policy own_or_admin_read on public.profiles for select to authenticated using (id = (select auth.uid()) or (select private.is_admin()));
create policy own_update on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

grant select on public.user_roles to authenticated;                      -- changed only by admin_set_role / set_seller_status
create policy own_or_admin_read on public.user_roles for select to authenticated using (user_id = (select auth.uid()) or (select private.is_admin()));

grant select (id, business_name, description, logo_url, is_house, created_at) on public.sellers to anon, authenticated;
grant update (business_name, description, logo_url) on public.sellers to authenticated;
create policy read_live_or_own on public.sellers for select to anon, authenticated
  using (private.seller_is_live(id) or user_id = (select auth.uid()) or (select private.is_admin()));
create policy own_update on public.sellers for update to authenticated
  using (user_id = (select auth.uid()) and private.seller_is_live(id)) with check (user_id = (select auth.uid()));

grant select on public.seller_institutions to anon, authenticated;
create policy read_live_or_own on public.seller_institutions for select to anon, authenticated
  using (private.seller_is_live(seller_id) or seller_id = (select private.my_seller_id()) or (select private.is_admin()));

grant select on public.seller_accounts to authenticated;
grant update (phone, bank_name, account_number, account_name) on public.seller_accounts to authenticated;
create policy own_or_admin_read on public.seller_accounts for select to authenticated
  using (seller_id = (select private.my_seller_id()) or (select private.is_admin()));
create policy own_update on public.seller_accounts for update to authenticated
  using (seller_id = (select private.my_seller_id())) with check (seller_id = (select private.my_seller_id()));

-- 6. Catalogue. Stock is NOT writable here: it changes only through place_order / cancel / set_stock.
grant select on public.products, public.product_images to anon, authenticated;
grant insert (seller_id, category_id, name, description, price_kobo, compare_at_kobo, stock, status) on public.products to authenticated;
grant update (category_id, name, description, price_kobo, compare_at_kobo, status) on public.products to authenticated;
grant insert, delete on public.product_images to authenticated;
grant update (sort_order) on public.product_images to authenticated;

create policy read_live_or_own on public.products for select to anon, authenticated
  using ((status = 'active' and private.seller_is_live(seller_id)) or seller_id = (select private.my_seller_id()) or (select private.is_admin()));
create policy seller_insert on public.products for insert to authenticated
  with check ((seller_id = (select private.my_seller_id()) and private.seller_is_live(seller_id)) or (select private.is_admin()));
create policy seller_update on public.products for update to authenticated
  using (seller_id = (select private.my_seller_id()) or (select private.is_admin()))
  with check ((seller_id = (select private.my_seller_id()) and private.seller_is_live(seller_id)) or (select private.is_admin()));

create policy read_visible on public.product_images for select to anon, authenticated
  using (exists (select 1 from public.products p where p.id = product_id));
create policy seller_write on public.product_images for all to authenticated
  using (exists (select 1 from public.products p where p.id = product_id and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))))
  with check (exists (select 1 from public.products p where p.id = product_id and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))));

grant select on public.stock_movements to authenticated;
create policy seller_or_admin_read on public.stock_movements for select to authenticated
  using ((select private.is_admin()) or exists (select 1 from public.products p where p.id = product_id and p.seller_id = (select private.my_seller_id())));

-- 7. Promotions: admins only. Shoppers use validate_promo(); nobody can list codes.
grant select, insert, update on public.promo_codes to authenticated;
grant select on public.promo_redemptions to authenticated;
create policy admin_only on public.promo_codes for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy admin_read on public.promo_redemptions for select to authenticated using ((select private.is_admin()));

-- 8. Orders: read-only for the browser. Customers see their own, riders see theirs, admins see all.
grant select on public.orders, public.order_items, public.order_events to authenticated;
create policy mine_or_assigned_or_admin on public.orders for select to authenticated
  using (user_id = (select auth.uid()) or rider_id = (select auth.uid()) or (select private.is_admin()));
create policy via_order on public.order_items for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id));
create policy via_order on public.order_events for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id));

grant select on public.payments to authenticated;
create policy admin_read on public.payments for select to authenticated using ((select private.is_admin()));

-- 9. Wallet and referrals: read your own.
grant select on public.wallet_ledger, public.referrals to authenticated;
create policy own_or_admin_read on public.wallet_ledger for select to authenticated using (user_id = (select auth.uid()) or (select private.is_admin()));
create policy own_or_admin_read on public.referrals for select to authenticated
  using (referrer_id = (select auth.uid()) or referred_id = (select auth.uid()) or (select private.is_admin()));

-- 10. Reviews: public to read; you can only write one for something you received.
grant select on public.reviews to anon, authenticated;
grant insert (product_id, order_item_id, user_id, rating, comment), delete on public.reviews to authenticated;
create policy read_visible on public.reviews for select to anon, authenticated
  using (exists (select 1 from public.products p where p.id = product_id));
create policy buyer_insert on public.reviews for insert to authenticated
  with check (user_id = (select auth.uid()) and private.can_review(order_item_id, product_id));
create policy own_or_admin_delete on public.reviews for delete to authenticated
  using (user_id = (select auth.uid()) or (select private.is_admin()));

-- 11. Money out and the audit trail.
grant select on public.payouts, public.audit_log to authenticated;
create policy own_or_admin_read on public.payouts for select to authenticated
  using (seller_id = (select private.my_seller_id()) or (select private.is_admin()));
create policy admin_read on public.audit_log for select to authenticated using ((select private.is_admin()));

-- 12. Functions the app may call. Everything else stays server-only.
grant execute on function public.validate_promo(text, bigint), public.wallet_balance(),
  public.place_order(jsonb, uuid, text, text, text, text, text, boolean, text),
  public.cancel_order(uuid, text), public.claim_referral(text), public.register_seller(text, uuid, text, text, text, text, text),
  public.set_stock(uuid, int, text), public.set_fulfilment_status(uuid, text, text),
  public.seller_balances(), public.seller_order_lines(int, int)
  to authenticated;
-- Admin-only inside (they check private.is_admin() themselves):
grant execute on function public.assign_rider(uuid, uuid), public.set_seller_status(uuid, text, text), public.set_seller_tier(uuid, text),
  public.set_seller_commission(uuid, int), public.admin_set_seller_institutions(uuid, uuid[]),
  public.record_payout(uuid, bigint, text, text), public.admin_set_role(uuid, public.app_role, boolean),
  public.admin_adjust_wallet(uuid, bigint, text), public.resolve_refund(text, uuid, boolean, text)
  to authenticated;
-- Server only:
grant execute on function public.apply_payment(text, text, text, bigint, text, text, jsonb), public.expire_unpaid_orders() to service_role;
grant all on all tables in schema public to service_role;
grant execute on all functions in schema private to service_role;

-- 13. Image uploads: sellers write only inside their own folder (<seller_id>/...). The unused receipts bucket gets no policies.
create policy "product images are public" on storage.objects for select using (bucket_id = 'product-images');
create policy "sellers upload to own folder" on storage.objects for insert to authenticated
  with check (bucket_id = 'product-images'
    and ((storage.foldername(name))[1] = (select private.my_seller_id())::text or (select private.is_admin())));
create policy "sellers change own files" on storage.objects for update to authenticated
  using (bucket_id = 'product-images'
    and ((storage.foldername(name))[1] = (select private.my_seller_id())::text or (select private.is_admin())));
create policy "sellers delete own files" on storage.objects for delete to authenticated
  using (bucket_id = 'product-images'
    and ((storage.foldername(name))[1] = (select private.my_seller_id())::text or (select private.is_admin())));
