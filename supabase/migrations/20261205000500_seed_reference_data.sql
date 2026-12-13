-- Starting values copied from the old app (config.js). Items marked PENDING are business decisions for Harmony;
-- change them any time from the admin screen (or with a one-line update) without touching code.

-- 1. Where DropCart can operate. All 54 African countries are listed; only Nigeria can take orders for now.
--    (Money is stored as whole "minor units" x100. Before switching on a country whose currency is not 2-decimal,
--    e.g. XOF, UGX, RWF, TND, the amount handling must be reviewed.)
insert into public.countries (code, name, currency, is_active) values
  ('DZ', 'Algeria', 'DZD', false),
  ('AO', 'Angola', 'AOA', false),
  ('BJ', 'Benin', 'XOF', false),
  ('BW', 'Botswana', 'BWP', false),
  ('BF', 'Burkina Faso', 'XOF', false),
  ('BI', 'Burundi', 'BIF', false),
  ('CV', 'Cabo Verde', 'CVE', false),
  ('CM', 'Cameroon', 'XAF', false),
  ('CF', 'Central African Republic', 'XAF', false),
  ('TD', 'Chad', 'XAF', false),
  ('KM', 'Comoros', 'KMF', false),
  ('CG', 'Republic of the Congo', 'XAF', false),
  ('CD', 'DR Congo', 'CDF', false),
  ('CI', 'Côte d''Ivoire', 'XOF', false),
  ('DJ', 'Djibouti', 'DJF', false),
  ('EG', 'Egypt', 'EGP', false),
  ('GQ', 'Equatorial Guinea', 'XAF', false),
  ('ER', 'Eritrea', 'ERN', false),
  ('SZ', 'Eswatini', 'SZL', false),
  ('ET', 'Ethiopia', 'ETB', false),
  ('GA', 'Gabon', 'XAF', false),
  ('GM', 'Gambia', 'GMD', false),
  ('GH', 'Ghana', 'GHS', false),
  ('GN', 'Guinea', 'GNF', false),
  ('GW', 'Guinea-Bissau', 'XOF', false),
  ('KE', 'Kenya', 'KES', false),
  ('LS', 'Lesotho', 'LSL', false),
  ('LR', 'Liberia', 'LRD', false),
  ('LY', 'Libya', 'LYD', false),
  ('MG', 'Madagascar', 'MGA', false),
  ('MW', 'Malawi', 'MWK', false),
  ('ML', 'Mali', 'XOF', false),
  ('MR', 'Mauritania', 'MRU', false),
  ('MU', 'Mauritius', 'MUR', false),
  ('MA', 'Morocco', 'MAD', false),
  ('MZ', 'Mozambique', 'MZN', false),
  ('NA', 'Namibia', 'NAD', false),
  ('NE', 'Niger', 'XOF', false),
  ('NG', 'Nigeria', 'NGN', true),
  ('RW', 'Rwanda', 'RWF', false),
  ('ST', 'São Tomé and Príncipe', 'STN', false),
  ('SN', 'Senegal', 'XOF', false),
  ('SC', 'Seychelles', 'SCR', false),
  ('SL', 'Sierra Leone', 'SLE', false),
  ('SO', 'Somalia', 'SOS', false),
  ('ZA', 'South Africa', 'ZAR', false),
  ('SS', 'South Sudan', 'SSP', false),
  ('SD', 'Sudan', 'SDG', false),
  ('TZ', 'Tanzania', 'TZS', false),
  ('TG', 'Togo', 'XOF', false),
  ('TN', 'Tunisia', 'TND', false),
  ('UG', 'Uganda', 'UGX', false),
  ('ZM', 'Zambia', 'ZMW', false),
  ('ZW', 'Zimbabwe', 'ZWG', false);

insert into public.regions (country_code, name) values
  ('NG', 'Abia'),
  ('NG', 'Adamawa'),
  ('NG', 'Akwa Ibom'),
  ('NG', 'Anambra'),
  ('NG', 'Bauchi'),
  ('NG', 'Bayelsa'),
  ('NG', 'Benue'),
  ('NG', 'Borno'),
  ('NG', 'Cross River'),
  ('NG', 'Delta'),
  ('NG', 'Ebonyi'),
  ('NG', 'Edo'),
  ('NG', 'Ekiti'),
  ('NG', 'Enugu'),
  ('NG', 'Gombe'),
  ('NG', 'Imo'),
  ('NG', 'Jigawa'),
  ('NG', 'Kaduna'),
  ('NG', 'Kano'),
  ('NG', 'Katsina'),
  ('NG', 'Kebbi'),
  ('NG', 'Kogi'),
  ('NG', 'Kwara'),
  ('NG', 'Lagos'),
  ('NG', 'Nasarawa'),
  ('NG', 'Niger'),
  ('NG', 'Ogun'),
  ('NG', 'Ondo'),
  ('NG', 'Osun'),
  ('NG', 'Oyo'),
  ('NG', 'Plateau'),
  ('NG', 'Rivers'),
  ('NG', 'Sokoto'),
  ('NG', 'Taraba'),
  ('NG', 'Yobe'),
  ('NG', 'Zamfara'),
  ('NG', 'FCT (Abuja)');

-- Institutions are added in bulk later from official lists. Start with University of Ibadan, live.
insert into public.institutions (region_id, name, short_name, kind, slug, status)
select r.id, 'University of Ibadan', 'UI', 'university', 'university-of-ibadan', 'live'
from public.regions r where r.country_code = 'NG' and r.name = 'Oyo';

-- 2. Seller plans.
insert into public.seller_tiers (code, name, max_products, monthly_fee_kobo, sort_order) values
  ('free',    'Starter Seller', 25,   0,        1),
  ('bronze',  'Campus Seller',  40,   250000,   2),
  ('gold',    'Power Seller',   65,   500000,   3),
  ('diamond', 'Elite Seller',   null, 1000000,  4);

-- 3. Delivery. Default steps (institution_id null) copied from the old app; decided on subtotal AFTER discounts.
--    An institution can later get steps of its own, which then replace these for that institution.
insert into public.delivery_fee_rules (institution_id, zone, min_subtotal_kobo, fee_kobo) values
  (null, 'campus', 0,         0),
  (null, 'campus', 1000000,   35000),
  (null, 'campus', 5000000,   50000),
  (null, 'campus', 10000000,  100000),
  (null, 'campus', 20000000,  250000);

insert into public.halls (institution_id, code, name, zone, delivery_enabled, sort_order)
select ui.id, v.code, v.name, v.zone, v.enabled, v.sort_order
from (values
  ('independence',  'Independence Hall',        'campus', true, 1),
  ('azikiwe',       'Nnamdi Azikwe Hall',       'campus', true, 2),
  ('bello',         'Sultan Bello Hall',        'campus', true, 3),
  ('kuti',          'Kuti Hall',                'campus', true, 4),
  ('mellanby',      'Mellanby Hall',            'campus', true, 5),
  ('tedder',        'Lord Tedder Hall',         'campus', true, 6),
  ('queen-elizabeth','Queens Elizabeth Hall',   'campus', true, 7),
  ('queen-idia',    'Queen Idia Hall',          'campus', true, 8),
  ('awolowo',       'Awolowo Hall',             'campus', true, 9),
  ('ith',           'I.T.H Hall',               'campus', true, 10),
  ('talent',        'Talent Hall',              'campus', true, 11),
  ('alexander-brown','Alexander Brown Hall',    'campus', true, 12),
  ('balewa',        'Tafawa Balewa Hall',       'campus', true, 13),
  ('abdusalami',    'Abubakar Abdusalami Hall', 'campus', true, 14),
  ('ogunsheye-pg',  'Ogunsheye P.G Hall',       'campus', true, 15),
  ('alumni-pg',     'Alumni P.G Hall',          'campus', true, 16),
  ('international-pg','International P.G Hall', 'campus', true, 17),
  -- PENDING: off-campus fee/areas. Switched off until decided (old app charged 0 and "contacted the customer").
  ('off-campus',    'Outside School (Off-Campus)', 'off_campus', false, 99)
) as v(code, name, zone, enabled, sort_order)
cross join (select id from public.institutions where slug = 'university-of-ibadan') ui;

-- 4. Categories. commission_bps is left empty on purpose: DropCart's cut per category is YOUR decision (1000 = 10%).
insert into public.categories (slug, name, sort_order) values
  ('gadgets-usb',   'Gadgets & USB Accessories',        1),
  ('kitchen',       'Kitchen Appliances & Accessories', 2),
  ('fashion',       'Fashion & Accessories',            3),
  ('computing',     'Computing',                        4),
  ('home',          'Home Accessories',                 5),
  ('stationery',    'Stationaries',                     6),
  ('beauty',        'Beauty & Personal Care',           7),
  ('phones-tablets','Phones & Tablets',                 8);

-- 5. Platform settings (all in the admin screen later).
insert into public.app_config (key, value, note) values
  ('order_expiry_minutes',    30,    'Unpaid orders are cancelled and stock released after this long'),
  ('max_unpaid_orders',       3,     'Most unpaid orders one person can hold at once (stops stock hoarding)'),
  ('min_order_kobo',          0,     'Smallest order after discounts, in kobo'),
  ('default_commission_bps',  0,     'PENDING: DropCart commission when neither the seller nor the category has its own rate (1000 = 10%)'),
  ('processing_fee_bps',      0,     'PENDING: payment-gateway fee passed on to sellers, like Jumia/AliExpress (150 = 1.5%). 0 = DropCart absorbs it'),
  ('referral_reward_kobo',    0,     'PENDING: credit to the referrer when their friend gets a first delivered order'),
  ('referral_welcome_kobo',   0,     'PENDING: credit to a new user who signs up with a referral code');

-- 6. DropCart's own shop. Products the platform sells itself belong to this seller; no commission is owed to anyone.
with s as (insert into public.sellers (business_name, description, is_house) values ('DropCart', 'Sold by DropCart', true) returning id),
     a as (insert into public.seller_accounts (seller_id, status, tier, approved_at) select id, 'approved', 'diamond', now() from s returning seller_id)
insert into public.seller_institutions (seller_id, institution_id)
select a.seller_id, i.id from a cross join public.institutions i where i.slug = 'university-of-ibadan';
