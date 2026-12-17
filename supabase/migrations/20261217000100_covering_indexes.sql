-- Speed: index every foreign key the database advisor flagged, so deleting or
-- joining on them stays fast as orders and users grow, plus the newest-first
-- order list that the admin page reads.
create index if not exists delivery_fee_rules_institution_id_idx on public.delivery_fee_rules (institution_id);
create index if not exists orders_hall_id_idx         on public.orders (hall_id);
create index if not exists orders_institution_id_idx  on public.orders (institution_id);
create index if not exists orders_promo_id_idx        on public.orders (promo_id);
create index if not exists orders_created_at_idx      on public.orders (created_at desc);
create index if not exists products_category_id_idx   on public.products (category_id);
create index if not exists profiles_hall_id_idx        on public.profiles (hall_id);
create index if not exists profiles_institution_id_idx on public.profiles (institution_id);
create index if not exists profiles_referred_by_idx    on public.profiles (referred_by);
create index if not exists promo_redemptions_user_id_idx on public.promo_redemptions (user_id);
create index if not exists referrals_referrer_id_idx   on public.referrals (referrer_id);
create index if not exists reviews_user_id_idx         on public.reviews (user_id);
create index if not exists seller_accounts_tier_idx    on public.seller_accounts (tier);
