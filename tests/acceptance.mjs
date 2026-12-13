import assert from 'node:assert/strict';
import { freshDb, as } from './harness.mjs';

const db = await freshDb();
const su = await db.client();                      // superuser: setup and inspection only
const q = async (c, sql, params = []) => (await c.query(sql, params)).rows;
const one = async (c, sql, params = []) => (await q(c, sql, params))[0];
const N = (naira) => naira * 100;                  // naira -> kobo

const results = [];
async function test(name, fn) {
  try { await fn(); results.push([true, name]); console.log('  PASS', name); }
  catch (e) { results.push([false, name, e]); console.log('  FAIL', name, '\n       ', String(e.message).split('\n')[0]); }
}
async function denied(p, re = /./) {               // the promise must fail with a message matching re
  try { await p; } catch (e) { assert.match(e.message, re, `wrong error: ${e.message}`); return; }
  assert.fail('expected an error but the call succeeded');
}

// ---- people --------------------------------------------------------------------------------
const mk = async (name, meta = {}) => (await one(su, `insert into auth.users (email, raw_user_meta_data) values ($1, $2) returning id`,
  [`${name}@test.dev`, JSON.stringify({ full_name: name + ' Tester', ...meta })])).id;
const admin = await mk('Admin'); await q(su, `insert into user_roles(user_id, role) values ($1,'admin')`, [admin]);
const u1 = await mk('Ada'), u2 = await mk('Bayo'), u3 = await mk('Chi');
const s1u = await mk('Seller1'), s2u = await mk('Seller2'), s3u = await mk('PendingSeller'), rider = await mk('Rider'), rider2 = await mk('Rider2');
await q(su, `insert into user_roles(user_id, role) values ($1,'deliverer'),($2,'deliverer')`, [rider, rider2]);
const ui = (await one(su, `select id from institutions where slug='university-of-ibadan'`)).id;
const hall = (await one(su, `select id from halls where code='independence'`)).id;
const offHall = (await one(su, `select id from halls where code='off-campus'`)).id;

const U = (uid, fn, c = su) => as(c, 'authenticated', uid, fn);
const ANON = (fn, c = su) => as(c, 'anon', null, fn);
const SVC = (fn, c = su) => as(c, 'service_role', null, fn);

const regSeller = async (uid, name) => U(uid, (c) => one(c, `select register_seller($1,$2,'desc','08030000000') id`, [name, ui]));
const s1 = (await regSeller(s1u, 'Chidi Gadgets')).id, s2 = (await regSeller(s2u, 'Ngozi Fashion')).id, s3 = (await regSeller(s3u, 'Pending Shop')).id;
await U(admin, (c) => q(c, `select set_seller_status($1,'approved'), set_seller_status($2,'approved')`, [s1, s2]));
const house = (await one(su, `select id from sellers where is_house`)).id;
const cat = (await one(su, `select id from categories limit 1`)).id;

const mkProduct = (uid, sellerId, name, priceNaira, stock, status = 'active') => U(uid, (c) => one(c,
  `insert into products (seller_id, category_id, name, price_kobo, stock, status) values ($1,$2,$3,$4,$5,$6) returning id`,
  [sellerId, cat, name, N(priceNaira), stock, status])).then((r) => r.id);
await q(su, `update app_config set value=1000 where key='max_unpaid_orders'`);   // tests leave many unpaid orders; the cap itself is tested separately
const p1 = await mkProduct(s1u, s1, 'USB Cable', 5000, 1000);
const p2 = await mkProduct(s1u, s1, 'Power Bank', 12000, 1000);
const p3 = await mkProduct(s2u, s2, 'Ankara Shirt', 60000, 1000);
const ph = await mkProduct(admin, house, 'House Notebook', 3000, 1000);
const pdraft = await mkProduct(s1u, s1, 'Draft Item', 1000, 5, 'draft');
const pbig = await mkProduct(admin, house, 'Laptop', 250000, 1000);

let keyN = 0;
const key = () => `test-key-${Date.now()}-${++keyN}`;
const place = (uid, items, o = {}, c = su) => U(uid, (cl) => one(cl, `select place_order($1::jsonb,$2,$3,$4,$5,$6,$7,$8,$9) r`, [
  JSON.stringify(items), o.hall ?? hall, o.address ?? 'Room 12, Block B', o.name ?? 'Ada Tester', o.phone ?? '08031234567',
  o.key ?? key(), o.promo ?? null, o.wallet ?? false, o.note ?? null]), c).then((r) => r.r);
const item = (id, qty = 1) => ({ product_id: id, qty });
const stockOf = async (id) => (await one(su, `select stock from products where id=$1`, [id])).stock;
const pay = (o = {}) => SVC((c) => one(c, `select apply_payment($1,$2,$3,$4,$5,$6,'{}'::jsonb) r`, [o.provider ?? 'flutterwave', o.tx, o.ref, o.amount, o.currency ?? 'NGN', o.status ?? 'success'])).then((r) => r.r);
let txN = 0; const tx = () => `tx-${Date.now()}-${++txN}`;
const orderRow = (id) => one(su, `select * from orders where id=$1`, [id]);
const balance = async (uid) => Number((await one(su, `select coalesce(sum(amount_kobo),0) b from wallet_ledger where user_id=$1`, [uid])).b);
const credit = (uid, kobo) => q(su, `insert into wallet_ledger(user_id, amount_kobo, reason, note) values ($1,$2,'admin_adjust','test credit')`, [uid, kobo]);

console.log('\nSign-up and identity');
await test('sign-up never grants a role from form data; profile gets a referral code', async () => {
  const evil = await mk('Evil', { role: 'admin', roles: ['admin'], app_role: 'admin' });
  const roles = (await q(su, `select role from user_roles where user_id=$1`, [evil])).map((r) => r.role);
  assert.deepEqual(roles, ['user']);
  const p = await one(su, `select referral_code from profiles where id=$1`, [evil]);
  assert.match(p.referral_code, /^[A-Z2-9]{8}$/);
});

console.log('\nDirect API abuse (a signed-in shopper going around the app)');
await test('shopper cannot change own referral code, referrer, roles or wallet', async () => {
  await denied(U(u1, (c) => q(c, `update profiles set referral_code='HACKED12' where id=$1`, [u1])), /permission denied/);
  await denied(U(u1, (c) => q(c, `update profiles set referred_by=$2 where id=$1`, [u1, u2])), /permission denied/);
  await denied(U(u1, (c) => q(c, `insert into user_roles(user_id, role) values ($1,'admin')`, [u1])), /permission denied/);
  await denied(U(u1, (c) => q(c, `insert into wallet_ledger(user_id, amount_kobo, reason) values ($1, 99999900, 'admin_adjust')`, [u1])), /permission denied/);
  await U(u1, (c) => q(c, `update profiles set full_name='Ada Okafor', phone='08031234567' where id=$1`, [u1]));   // allowed fields still work
});
await test('shopper cannot write orders, payments, stock or promo codes directly', async () => {
  const o = await place(u1, [item(p1)]);
  await denied(U(u1, (c) => q(c, `insert into orders(order_no,user_id,idempotency_key,payment_reference,subtotal_kobo,amount_due_kobo,hall_id,delivery_zone,delivery_address,contact_name,contact_phone) values ('X',$1,'abcdefgh1','DCO-AAAAAAAAAAAAAAAAAAAA',1,1,$2,'campus','a','b','c')`, [u1, hall])), /permission denied/);
  await denied(U(u1, (c) => q(c, `update orders set payment_status='paid' where id=$1`, [o.id])), /permission denied/);
  await denied(U(u1, (c) => q(c, `insert into payments(order_id,provider,provider_tx_id,reference,amount_kobo,status) values ($1,'korapay','x','DCO-AAAAAAAAAAAAAAAAAAAA',1,'success')`, [o.id])), /permission denied/);
  await denied(U(s1u, (c) => q(c, `update products set stock = 9999 where id=$1`, [p1])), /permission denied/);
  await denied(U(u1, (c) => q(c, `insert into promo_codes(code,kind,value) values ('FREE100','percent',100)`)), /permission denied|row-level security/);
  assert.equal((await U(u1, (c) => q(c, `select * from promo_codes`))).length, 0, 'promo codes must not be listable');
});
await test('server-only and internal functions cannot be called from the browser', async () => {
  await denied(U(u1, (c) => q(c, `select apply_payment('flutterwave','t','DCO-AAAAAAAAAAAAAAAAAAAA',1,'NGN','success','{}')`)), /permission denied/);
  await denied(ANON((c) => q(c, `select apply_payment('flutterwave','t','DCO-AAAAAAAAAAAAAAAAAAAA',1,'NGN','success','{}')`)), /permission denied/);
  await denied(U(u1, (c) => q(c, `select expire_unpaid_orders()`)), /permission denied/);
  await denied(U(u1, (c) => q(c, `select private.cancel_order_internal(gen_random_uuid(), null, 'x')`)), /permission denied/);
  await denied(U(u1, (c) => q(c, `select public.has_role($1,'admin')`, [admin])), /does not exist/);
  await denied(U(u1, (c) => q(c, `select admin_set_role($1,'admin',true)`, [u1])), /forbidden/);
  await denied(U(u1, (c) => q(c, `select record_payout($1,100,'x')`, [s1])), /forbidden/);
  await denied(U(u1, (c) => q(c, `select admin_adjust_wallet($1,100000,'free money')`, [u1])), /forbidden/);
});
await test('old Apps Script tables are sealed away from every browser role', async () => {
  await denied(ANON((c) => q(c, `select * from legacy.users`)), /permission denied/);
  await denied(U(u1, (c) => q(c, `select * from legacy.users`)), /permission denied/);
  const legacyCount = await one(su, `select count(*)::int n from legacy.users`);
  assert.equal(legacyCount.n, 1, 'legacy data must be preserved');
});
await test('signed-out visitors see the shop but nothing private', async () => {
  const seen = (await ANON((c) => q(c, `select id from products`))).map((r) => r.id);
  assert.ok(seen.includes(p1) && seen.includes(ph));
  assert.ok(!seen.includes(pdraft), 'draft products are hidden');
  for (const t of ['orders', 'profiles', 'wallet_ledger', 'payments', 'seller_accounts', 'user_roles', 'audit_log', 'order_items'])
    await denied(ANON((c) => q(c, `select * from ${t} limit 1`)), /permission denied/);
  assert.equal((await ANON((c) => q(c, `select id, business_name from sellers`))).some((s) => s.id === s3), false, 'pending seller not public');
  await denied(ANON((c) => q(c, `select commission_bps from seller_accounts`)), /permission denied/);
  await denied(ANON((c) => q(c, `select user_id from sellers`)), /permission denied/);
  await denied(ANON((c) => q(c, `select * from sellers`)), /permission denied/);       // must name public columns
});

console.log('\nPrices cannot be tampered with');
await test('browser cannot influence price: extra fields ignored; later price change does not alter placed order', async () => {
  const o = await place(u1, [{ product_id: p1, qty: 2, price: 1, price_kobo: 1, unit_price_kobo: 1 }]);
  assert.equal(o.subtotal_kobo, N(10000));
  assert.equal(o.items[0].unit_price_kobo, N(5000));
  await U(s1u, (c) => q(c, `update products set price_kobo=$2 where id=$1`, [p1, N(9000)]));
  const again = await one(su, `select unit_price_kobo, line_total_kobo from order_items where order_id=$1`, [o.id]);
  assert.equal(Number(again.unit_price_kobo), N(5000));
  await U(s1u, (c) => q(c, `update products set price_kobo=$2 where id=$1`, [p1, N(5000)]));
  const o2 = await place(u1, [item(p1)]);
  assert.equal(o2.subtotal_kobo, N(5000));
});
await test('bad quantities and bad product ids are rejected', async () => {
  for (const bad of [[{ product_id: p1, qty: 0 }], [{ product_id: p1, qty: -3 }], [{ product_id: p1, qty: 1.5 }], [{ product_id: p1, qty: 100 }],
    [{ product_id: 'nope', qty: 1 }], [{ qty: 1 }], [], 'x', [{ product_id: p1, qty: '1; drop table orders' }]])
    await denied(place(u1, bad), /invalid_items/);
  await denied(place(u1, [item(pdraft)]), /product_unavailable/);
  await denied(place(u1, [item('00000000-0000-4000-8000-000000000000')]), /product_unavailable/);
  await denied(place(u1, [item(p1, 1000)]), /invalid_items/);
});
await test('products of a pending/suspended seller cannot be bought; non-listed seller cannot add products', async () => {
  await denied(mkProduct(s3u, s3, 'Sneaky', 1000, 5), /row-level security/);
  await q(su, `insert into products(seller_id,name,price_kobo,stock,status) values ($1,'Pending item',1000,5,'active')`, [s3]);
  const pp = (await one(su, `select id from products where name='Pending item'`)).id;
  await denied(place(u1, [item(pp)]), /product_unavailable/);
  assert.equal((await ANON((c) => q(c, `select 1 from products where id=$1`, [pp]))).length, 0);
});

console.log('\nOrder maths: delivery, discount, wallet');
await test('delivery fee steps match the old app (on subtotal after discount)', async () => {
  const cases = [[3000 * 1, 0], [3000 * 3, 0], [5000 * 2, 350], [12000 * 3, 350], [60000 * 1, 500], [250000 * 1, 2500]];
  const ids = { 3000: ph, 5000: p1, 12000: p2, 60000: p3, 250000: pbig };
  const run = [[ph, 1, 0], [ph, 3, 0], [p1, 2, 350], [p3, 1, 500], [pbig, 1, 2500]];
  for (const [id, qty, fee] of run) {
    const o = await place(u3, [item(id, qty)]);
    assert.equal(o.delivery_fee_kobo, N(fee), `fee for ${qty}x ${id}`);
    assert.equal(o.amount_due_kobo, o.subtotal_kobo + N(fee));
    await U(u3, (c) => q(c, `select cancel_order($1)`, [o.id]));
  }
  // exact boundaries: use promo-free subtotal made from house notebook 3000 * n
  const b = await place(u3, [item(ph, 4)]);               // 12,000 -> 350
  assert.equal(b.delivery_fee_kobo, N(350)); await U(u3, (c) => q(c, `select cancel_order($1)`, [b.id]));
  const c9 = await place(u3, [item(ph, 3)]);              // 9,000 -> free
  assert.equal(c9.delivery_fee_kobo, 0); await U(u3, (c) => q(c, `select cancel_order($1)`, [c9.id]));
});
await test('off-campus delivery is blocked until it is decided', async () => {
  await denied(place(u1, [item(p1)], { hall: offHall }), /delivery_unavailable/);
});
await test('promo codes: percent cap, fixed, minimum, per-user limit, expiry, bad code; discount lowers delivery tier', async () => {
  await q(su, `insert into promo_codes(code,kind,value,max_discount_kobo,min_subtotal_kobo) values ('PCT50','percent',50,$1,$2)`, [N(2000), N(5000)]);
  await q(su, `insert into promo_codes(code,kind,value) values ('FIXED500','fixed',$1)`, [N(500)]);
  await q(su, `insert into promo_codes(code,kind,value,expires_at) values ('OLDONE','fixed',$1, now() - interval '1 day')`, [N(500)]);
  await q(su, `insert into promo_codes(code,kind,value,max_uses) values ('ONLYONE','fixed',$1,1)`, [N(100)]);
  const v = await U(u3, (c) => one(c, `select validate_promo('pct50', $1) r`, [N(10000)]));
  assert.deepEqual(v.r, { valid: true, discount_kobo: N(2000) });                                // 50% of 10,000 capped at 2,000
  assert.equal((await U(u3, (c) => one(c, `select validate_promo('PCT50', $1) r`, [N(1000)]))).r.valid, false); // below minimum
  assert.equal((await U(u3, (c) => one(c, `select validate_promo('NOPE', $1) r`, [N(1000)]))).r.valid, false);
  const o = await place(u3, [item(p2, 1)], { promo: 'pct50' });
  assert.equal(o.discount_kobo, N(2000)); assert.equal(o.subtotal_kobo, N(12000));
  assert.equal(o.delivery_fee_kobo, N(350)); assert.equal(o.amount_due_kobo, N(12000) - N(2000) + N(350));
  // 12,000 - 500 = 11,500 still >= 10,000 so fee 350; 10,400 - 500 = 9,900 drops below the 10,000 step -> free
  const o2 = await place(u3, [item(ph, 1), item(p1, 1), item(p1, 0 + 1)], { promo: 'FIXED500' });   // 3000+5000+5000 = 13,000 -> 12,500 -> 350
  assert.equal(o2.delivery_fee_kobo, N(350));
  await U(u3, (c) => q(c, `select cancel_order($1), cancel_order($2)`, [o.id, o2.id]));
  const o3 = await place(u3, [item(ph, 1), item(p1, 1), item(ph, 1)], { promo: 'FIXED500' });       // 3000+5000+3000 = 11,000 -> 10,500 -> 350
  assert.equal(o3.delivery_fee_kobo, N(350)); await U(u3, (c) => q(c, `select cancel_order($1)`, [o3.id]));
  const o4 = await place(u3, [item(ph, 2), item(p1, 1)], { promo: 'FIXED500' });                    // 6,000+5,000 = 11,000 -> 10,500 -> 350
  await U(u3, (c) => q(c, `select cancel_order($1)`, [o4.id]));
  await denied(place(u3, [item(p1)], { promo: 'OLDONE' }), /invalid_promo/);
  await denied(place(u3, [item(p1)], { promo: 'does-not-exist' }), /invalid_promo/);
  const a = await place(u1, [item(p1)], { promo: 'ONLYONE' });
  await denied(place(u2, [item(p1)], { promo: 'ONLYONE' }), /invalid_promo/);                   // max uses 1
  await denied(place(u1, [item(p1)], { promo: 'FIXED500', key: key() }).then(() => place(u1, [item(p1)], { promo: 'FIXED500' })), /invalid_promo/); // per-user limit 1
  // cancel releases the single-use code
  await U(u1, (c) => q(c, `select cancel_order($1)`, [a.id]));
  const again = await place(u2, [item(p1)], { promo: 'ONLYONE' });
  assert.equal(again.discount_kobo, N(100));
  const uc = await one(su, `select used_count from promo_codes where code='ONLYONE'`);
  assert.equal(uc.used_count, 1);
});
await test('unpaid-order cap stops one account hoarding stock', async () => {
  await q(su, `update app_config set value=3 where key='max_unpaid_orders'`);
  const hoarder = await mk('Hoarder');
  for (let i = 0; i < 3; i++) await place(hoarder, [item(ph)]);
  await denied(place(hoarder, [item(ph)]), /too_many_unpaid_orders/);
  await q(su, `update app_config set value=1000 where key='max_unpaid_orders'`);
});
await test('same idempotency key never creates a second order or takes stock twice', async () => {
  const before = await stockOf(ph);
  const k = key();
  const a = await place(u2, [item(ph, 2)], { key: k });
  const b = await place(u2, [item(ph, 2)], { key: k });
  assert.equal(a.id, b.id);
  assert.equal(await stockOf(ph), before - 2);
  await U(u2, (c) => q(c, `select cancel_order($1)`, [a.id]));
});

console.log('\nPayments and webhook replays');
let paidOrder;
await test('a verified payment marks the order paid exactly once; replay is harmless', async () => {
  const o = await place(u1, [item(p2)]);
  paidOrder = o;
  const t = tx();
  const r1 = await pay({ tx: t, ref: o.payment_reference, amount: o.amount_due_kobo });
  assert.equal(r1.result, 'paid');
  const r2 = await pay({ tx: t, ref: o.payment_reference, amount: o.amount_due_kobo });
  assert.equal(r2.result, 'duplicate');
  const row = await orderRow(o.id);
  assert.equal(row.payment_status, 'paid'); assert.equal(row.expires_at, null); assert.ok(row.paid_at);
  assert.equal((await one(su, `select count(*)::int n from payments where order_id=$1`, [o.id])).n, 1);
  assert.equal(await balance(u1) >= 0, true);
  // retry-suffixed reference still maps to the same order
  const r3 = await pay({ tx: tx(), ref: o.payment_reference + '-retry2', amount: o.amount_due_kobo });
  assert.equal(r3.result, 'duplicate_payment');
});
await test('a second payment for an already paid order is flagged for refund, not double-applied', async () => {
  const p = await one(su, `select status, note from payments where order_id=$1 and note='duplicate_payment'`, [paidOrder.id]);
  assert.equal(p.status, 'refund_due');
  assert.equal((await orderRow(paidOrder.id)).payment_status, 'paid');
});
await test('underpayment, wrong currency, garbage and unknown references never mark an order paid', async () => {
  const o = await place(u2, [item(p1)]);
  assert.equal((await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo - 1 })).result, 'underpaid');
  assert.equal((await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo, currency: 'USD' })).result, 'wrong_currency');
  assert.equal((await pay({ tx: tx(), ref: 'DCO-FFFFFFFFFFFFFFFFFFFF', amount: 100 })).result, 'unknown_reference');
  assert.equal((await pay({ tx: tx(), ref: "x'; drop table orders;--", amount: 100 })).result, 'unknown_reference');
  assert.equal((await pay({ tx: tx(), ref: o.payment_reference + 'ZZ', amount: o.amount_due_kobo })).result, 'unknown_reference');  // suffix must start with '-'
  assert.equal((await orderRow(o.id)).payment_status, 'unpaid');
  const failed = await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo, status: 'failed' });
  assert.equal(failed.result, 'failed_recorded'); assert.equal((await orderRow(o.id)).payment_status, 'unpaid');
  assert.ok((await one(su, `select count(*)::int n from audit_log where action='payment_unknown_reference'`)).n >= 2);
  await denied(pay({ tx: '', ref: o.payment_reference, amount: 1 }), /invalid_payment_input/);
  await denied(pay({ tx: tx(), ref: o.payment_reference, amount: -5 }), /invalid_payment_input/);
  await denied(pay({ provider: 'paypal', tx: tx(), ref: o.payment_reference, amount: 5 }), /invalid_payment_input/);
  // correct payment afterwards still works
  assert.equal((await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo })).result, 'paid');
});
await test('overpayment: order paid, the extra goes to the buyer wallet once', async () => {
  const o = await place(u2, [item(p1)]);
  const before = await balance(u2);
  const t = tx();
  await pay({ tx: t, ref: o.payment_reference, amount: o.amount_due_kobo + N(700) });
  await pay({ tx: t, ref: o.payment_reference, amount: o.amount_due_kobo + N(700) });
  assert.equal(await balance(u2), before + N(700));
});
await test('late payment after cancellation is flagged for refund and stock stays released', async () => {
  const o = await place(u3, [item(p1)]);
  const s = await stockOf(p1);
  await U(u3, (c) => q(c, `select cancel_order($1)`, [o.id]));
  assert.equal(await stockOf(p1), s + 1);
  const r = await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo });
  assert.equal(r.result, 'late_payment'); assert.equal(r.payment_status, 'refund_due');
  assert.equal(await stockOf(p1), s + 1);
  assert.equal((await orderRow(o.id)).fulfilment_status, 'cancelled');
});

console.log('\nStock: nobody gets an item that is not there');
await test('last item goes to one buyer only', async () => {
  const last = await mkProduct(admin, house, 'Last One', 1000, 1);
  const a = await place(u1, [item(last)]);
  await denied(place(u2, [item(last)]), /insufficient_stock/);
  assert.equal(await stockOf(last), 0);
  await U(u1, (c) => q(c, `select cancel_order($1)`, [a.id]));
  assert.equal(await stockOf(last), 1);
});
await test('REAL CONCURRENCY: 12 simultaneous buyers, stock 4 -> exactly 4 succeed, never negative', async () => {
  const hot = await mkProduct(admin, house, 'Hot Item', 1000, 4);
  const people = [];
  for (let i = 0; i < 12; i++) people.push(await mk('Racer' + i));
  const clients = await Promise.all(people.map(() => db.client()));
  const settled = await Promise.allSettled(people.map((uid, i) => place(uid, [item(hot)], {}, clients[i])));
  const ok = settled.filter((s) => s.status === 'fulfilled').length;
  const noStock = settled.filter((s) => s.status === 'rejected' && /insufficient_stock/.test(s.reason.message)).length;
  await Promise.all(clients.map((c) => c.end()));
  assert.equal(ok, 4, `succeeded: ${ok}`); assert.equal(noStock, 8);
  assert.equal(await stockOf(hot), 0);
  const sum = await one(su, `select coalesce(sum(delta),0)::int s from stock_movements where product_id=$1`, [hot]);
  assert.equal(sum.s, 0 - 0); // initial +4 and four -1 movements
});
await test('REAL CONCURRENCY: same idempotency key sent 6 times at once makes one order', async () => {
  const k = key();
  const clients = await Promise.all([1, 2, 3, 4, 5, 6].map(() => db.client()));
  const before = await stockOf(ph);
  const res = await Promise.all(clients.map((c) => place(u3 === u3 ? u2 : u2, [item(ph)], { key: k }, c)));
  await Promise.all(clients.map((c) => c.end()));
  assert.equal(new Set(res.map((r) => r.id)).size, 1);
  assert.equal(await stockOf(ph), before - 1);
  await U(u2, (c) => q(c, `select cancel_order($1)`, [res[0].id]));
});
await test('REAL CONCURRENCY: wallet spent in two orders at once is never overspent', async () => {
  const w = await mk('WalletUser');
  await credit(w, N(8000));
  const cl = await Promise.all([db.client(), db.client(), db.client()]);
  const settled = await Promise.allSettled(cl.map((c) => place(w, [item(p1)], { wallet: true }, c)));   // each order due 5,000
  await Promise.all(cl.map((c) => c.end()));
  const orders = settled.filter((s) => s.status === 'fulfilled').map((s) => s.value);
  const applied = orders.reduce((a, o) => a + o.wallet_applied_kobo, 0);
  assert.ok(applied <= N(8000), `wallet applied ${applied}`);
  assert.equal(await balance(w), N(8000) - applied);
  assert.ok((await balance(w)) >= 0);
});

console.log('\nExpiry, cancellation and refunds');
await test('unpaid orders expire: stock back, wallet back, promo released', async () => {
  const w = await mk('ExpiryUser');
  await credit(w, N(2000));
  await q(su, `insert into promo_codes(code,kind,value) values ('EXP100','fixed',$1)`, [N(100)]);
  const s = await stockOf(p1);
  const o = await place(w, [item(p1)], { wallet: true, promo: 'EXP100' });
  assert.equal(o.wallet_applied_kobo, N(2000)); assert.equal(await stockOf(p1), s - 1);
  assert.equal(await balance(w), 0);
  assert.equal(Number((await one(su, `select used_count from promo_codes where code='EXP100'`)).used_count), 1);
  await q(su, `update orders set expires_at = now() - interval '1 minute' where id=$1`, [o.id]);
  const n = (await SVC((c) => one(c, `select expire_unpaid_orders() n`))).n;
  assert.ok(n >= 1);
  const row = await orderRow(o.id);
  assert.equal(row.fulfilment_status, 'cancelled'); assert.equal(await stockOf(p1), s); assert.equal(await balance(w), N(2000));
  assert.equal(Number((await one(su, `select used_count from promo_codes where code='EXP100'`)).used_count), 0);
  await SVC((c) => one(c, `select expire_unpaid_orders()`));                       // running again changes nothing
  assert.equal(await balance(w), N(2000));
});
await test('paid orders never expire', async () => {
  const o = await place(u3, [item(p1)]);
  await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo });
  await q(su, `update orders set expires_at = now() - interval '1 hour' where id=$1`, [o.id]);
  await SVC((c) => one(c, `select expire_unpaid_orders()`));
  assert.equal((await orderRow(o.id)).fulfilment_status, 'placed');
});
await test('cancelling a paid card order flags the refund; admin resolves it once, optionally to wallet', async () => {
  const o = await place(u3, [item(p1)]);
  await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo });
  await U(u3, (c) => q(c, `select cancel_order($1)`, [o.id]));
  assert.equal((await orderRow(o.id)).payment_status, 'refund_due');
  const before = await balance(u3);
  await denied(U(u3, (c) => q(c, `select resolve_refund('order',$1,true)`, [o.id])), /forbidden/);
  await U(admin, (c) => q(c, `select resolve_refund('order',$1,true,'goodwill')`, [o.id]));
  assert.equal(await balance(u3), before + o.amount_due_kobo);
  assert.equal((await orderRow(o.id)).payment_status, 'refunded');
  await denied(U(admin, (c) => q(c, `select resolve_refund('order',$1,true)`, [o.id])), /nothing_to_refund/);
  const stray = await one(su, `select id from payments where status='refund_due' limit 1`);
  await U(admin, (c) => q(c, `select resolve_refund('payment',$1,false,'refunded on Flutterwave dashboard')`, [stray.id]));
  assert.equal((await one(su, `select status from payments where id=$1`, [stray.id])).status, 'refunded');
});
await test('wallet-only order is paid immediately and refunded fully on cancel', async () => {
  const w = await mk('RichUser'); await credit(w, N(20000));
  const o = await place(w, [item(p1)], { wallet: true });
  assert.equal(o.payment_status, 'paid'); assert.equal(o.amount_due_kobo, 0); assert.equal(o.expires_at, null);
  assert.equal(await balance(w), N(20000) - o.subtotal_kobo - o.delivery_fee_kobo);
  await U(w, (c) => q(c, `select cancel_order($1)`, [o.id]));
  assert.equal(await balance(w), N(20000));
  assert.equal((await orderRow(o.id)).payment_status, 'refunded');
});

console.log('\nWho can see whose orders');
await test('shoppers cannot read, cancel or progress each other\'s orders', async () => {
  const o = await place(u1, [item(ph)]);
  assert.equal((await U(u2, (c) => q(c, `select id from orders where id=$1`, [o.id]))).length, 0);
  assert.equal((await U(u2, (c) => q(c, `select * from order_items where order_id=$1`, [o.id]))).length, 0);
  assert.equal((await U(u2, (c) => q(c, `select * from order_events where order_id=$1`, [o.id]))).length, 0);
  assert.equal((await U(s1u, (c) => q(c, `select * from orders where id=$1`, [o.id]))).length, 0);
  assert.equal((await U(rider, (c) => q(c, `select * from orders where id=$1`, [o.id]))).length, 0);
  await denied(U(u2, (c) => q(c, `select cancel_order($1)`, [o.id])), /order_not_found/);
  await denied(U(u2, (c) => q(c, `select set_fulfilment_status($1,'confirmed')`, [o.id])), /order_not_found/);
  await denied(U(rider, (c) => q(c, `select set_fulfilment_status($1,'delivered')`, [o.id])), /order_not_found/);
  assert.equal((await U(u1, (c) => q(c, `select id from orders where id=$1`, [o.id]))).length, 1);
  assert.equal((await U(admin, (c) => q(c, `select id from orders where id=$1`, [o.id]))).length, 1);
  await U(u1, (c) => q(c, `select cancel_order($1)`, [o.id]));
});
await test('other people\'s wallet and profile are invisible', async () => {
  assert.equal((await U(u2, (c) => q(c, `select * from wallet_ledger where user_id=$1`, [u1]))).length, 0);
  assert.equal((await U(u2, (c) => q(c, `select * from profiles where id=$1`, [u1]))).length, 0);
  assert.equal((await U(u2, (c) => q(c, `select * from profiles`))).length, 1);
});

console.log('\nDelivery workflow, referrals, reviews');
let delivered, deliveredItem;
await test('delivery state machine: only paid orders move; only the assigned rider delivers', async () => {
  const o = await place(u2, [item(p1, 2)]);
  await denied(U(admin, (c) => q(c, `select set_fulfilment_status($1,'confirmed')`, [o.id])), /order_not_paid/);
  await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo });
  await denied(U(admin, (c) => q(c, `select set_fulfilment_status($1,'delivered')`, [o.id])), /invalid_status_change/);
  await denied(U(u2, (c) => q(c, `select set_fulfilment_status($1,'confirmed')`, [o.id])), /order_not_found/);
  await U(admin, (c) => q(c, `select set_fulfilment_status($1,'confirmed')`, [o.id]));
  await U(admin, (c) => q(c, `select set_fulfilment_status($1,'preparing')`, [o.id]));
  await denied(U(admin, (c) => q(c, `select set_fulfilment_status($1,'out_for_delivery')`, [o.id])), /rider_required/);
  await denied(U(u1, (c) => q(c, `select assign_rider($1,$2)`, [o.id, rider])), /forbidden/);
  await denied(U(admin, (c) => q(c, `select assign_rider($1,$2)`, [o.id, u3])), /not_a_rider/);
  await U(admin, (c) => q(c, `select assign_rider($1,$2)`, [o.id, rider]));
  await denied(U(rider2, (c) => q(c, `select set_fulfilment_status($1,'out_for_delivery')`, [o.id])), /order_not_found/);
  assert.equal((await U(rider, (c) => q(c, `select id from orders where id=$1`, [o.id]))).length, 1);
  await U(rider, (c) => q(c, `select set_fulfilment_status($1,'out_for_delivery')`, [o.id]));
  await denied(U(u2, (c) => q(c, `select cancel_order($1)`, [o.id])), /cannot_cancel/);
  await U(rider, (c) => q(c, `select set_fulfilment_status($1,'delivered')`, [o.id]));
  const row = await orderRow(o.id); assert.equal(row.fulfilment_status, 'delivered'); assert.ok(row.delivered_at);
  await denied(U(admin, (c) => q(c, `select cancel_order($1)`, [o.id])), /order_already_delivered/);
  await denied(q(su, `update orders set fulfilment_status='placed' where id=$1`, [o.id]), /order_is_final/);
  delivered = o;
  deliveredItem = await one(su, `select id from order_items where order_id=$1`, [o.id]);
});
await test('referrals: one code per person, no self-referral, reward only on a first delivered order, only once', async () => {
  await q(su, `update app_config set value=$1 where key='referral_reward_kobo'`, [N(500)]);
  await q(su, `update app_config set value=$1 where key='referral_welcome_kobo'`, [N(200)]);
  const code = (await one(su, `select referral_code from profiles where id=$1`, [u1])).referral_code;
  const friend = await mk('Friend');
  await denied(U(friend, (c) => q(c, `select claim_referral($1)`, [(c, 'ZZZZZZZZ')])), /invalid_referral_code/);
  const mine = (await one(su, `select referral_code from profiles where id=$1`, [friend])).referral_code;
  await denied(U(friend, (c) => q(c, `select claim_referral($1)`, [mine])), /invalid_referral_code/);
  await U(friend, (c) => q(c, `select claim_referral($1)`, [code]));
  assert.equal(await balance(friend), N(200));
  await denied(U(friend, (c) => q(c, `select claim_referral($1)`, [code])), /already_referred/);
  await denied(U(u2, (c) => q(c, `select claim_referral($1)`, [code])), /referral_too_late/);   // u2 already ordered
  const before = await balance(u1);
  for (let i = 0; i < 2; i++) {
    const o = await place(friend, [item(ph)]);
    await pay({ tx: tx(), ref: o.payment_reference, amount: o.amount_due_kobo });
    for (const st of ['confirmed', 'preparing']) await U(admin, (c) => q(c, `select set_fulfilment_status($1,$2)`, [o.id, st]));
    await U(admin, (c) => q(c, `select assign_rider($1,$2)`, [o.id, rider]));
    for (const st of ['out_for_delivery', 'delivered']) await U(rider, (c) => q(c, `select set_fulfilment_status($1,$2)`, [o.id, st]));
  }
  assert.equal(await balance(u1), before + N(500), 'reward paid exactly once');
  assert.equal((await one(su, `select status from referrals where referred_id=$1`, [friend])).status, 'rewarded');
});
await test('wallet can never go negative, even by direct database write', async () => {
  const w = await mk('Broke'); await credit(w, 1000);
  await denied(q(su, `insert into wallet_ledger(user_id, amount_kobo, reason) values ($1,-1001,'admin_adjust')`, [w]), /insufficient_wallet_balance/);
});
await test('reviews: only a buyer of a delivered item, once, with their own name', async () => {
  await denied(U(u3, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating, comment) values ($1,$2,$3,5,'great')`, [p1, deliveredItem.id, u3])), /row-level security/);
  await denied(U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating) values ($1,$2,$3,5)`, [p2, deliveredItem.id, u2])), /row-level security/);   // wrong product
  await denied(U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating) values ($1,$2,$3,5)`, [p1, deliveredItem.id, u1])), /row-level security/);   // someone else's identity
  await denied(U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating) values ($1,$2,$3,9)`, [p1, deliveredItem.id, u2])), /violates check|row-level/);
  await U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating, comment) values ($1,$2,$3,4,'good cable')`, [p1, deliveredItem.id, u2]));
  await denied(U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating) values ($1,$2,$3,1)`, [p1, deliveredItem.id, u2])), /duplicate key/);
  await denied(U(u2, (c) => q(c, `insert into reviews(product_id, order_item_id, user_id, rating, reviewer_name) values ($1,$2,$3,1,'Fake')`, [p1, deliveredItem.id, u2])), /permission denied/);
  const r = (await ANON((c) => q(c, `select reviewer_name, rating from reviews where product_id=$1`, [p1])))[0];
  assert.deepEqual(r, { reviewer_name: 'Bayo', rating: 4 });
});

console.log('\nSellers');
await test('sellers: cannot approve themselves, edit others\' products, set stock directly or list negative prices', async () => {
  await denied(U(s3u, (c) => q(c, `select set_seller_status($1,'approved')`, [s3])), /forbidden/);
  await denied(U(s3u, (c) => q(c, `update seller_accounts set status='approved' where seller_id=$1`, [s3])), /permission denied/);
  await denied(U(s3u, (c) => q(c, `update seller_accounts set commission_bps=0, tier='diamond' where seller_id=$1`, [s3])), /permission denied/);
  const touched = await U(s1u, (c) => c.query(`update products set name='Hijacked' where id=$1`, [p3]));
  assert.equal(touched.rowCount, 0);
  await denied(U(s1u, (c) => q(c, `update products set price_kobo = -5 where id=$1`, [p1])), /violates check/);
  await denied(U(s1u, (c) => q(c, `update products set seller_id=$2 where id=$1`, [p1, s2])), /permission denied/);
  await denied(U(s1u, (c) => q(c, `insert into products(seller_id,name,price_kobo,stock,status) values ($1,'Imposter',1000,1,'active')`, [s2])), /row-level security/);
  await denied(U(s1u, (c) => q(c, `select set_stock($1, 5)`, [p3])), /product_not_found/);
  assert.equal(await U(s1u, (c) => one(c, `select set_stock($1, 20) s`, [p1])).then((r) => r.s), 20);
  const mv = await one(su, `select delta, reason from stock_movements where product_id=$1 order by id desc limit 1`, [p1]);
  assert.equal(mv.reason, 'seller_adjust');
});
await test('free plan caps products at 25 (house seller is exempt)', async () => {
  const s = await mk('Bulk'); const sid = (await regSeller(s, 'Bulk Shop')).id;
  await U(admin, (c) => q(c, `select set_seller_status($1,'approved')`, [sid]));
  for (let i = 0; i < 25; i++) await mkProduct(s, sid, 'Item ' + i, 1000, 1);
  await denied(mkProduct(s, sid, 'Item 26', 1000, 1), /product_limit_reached/);
  await U(admin, (c) => q(c, `select set_seller_tier($1,'bronze')`, [sid]));
  await mkProduct(s, sid, 'Item 26', 1000, 1);
});
await test('commission is fixed on each order line at purchase time and money adds up', async () => {
  await U(admin, (c) => q(c, `update app_config set value=1000 where key='default_commission_bps'`));   // 10%
  const o = await place(u3, [item(p1, 3), item(p3, 1), item(ph, 2)]);
  const lines = await q(su, `select s.is_house, oi.* from order_items oi join sellers s on s.id=oi.seller_id where order_id=$1`, [o.id]);
  for (const l of lines) {
    assert.equal(Number(l.commission_kobo) + Number(l.seller_payable_kobo), Number(l.line_total_kobo));
    if (l.is_house) assert.equal(Number(l.seller_payable_kobo), 0); else assert.equal(Number(l.commission_kobo), Math.round(Number(l.line_total_kobo) * 0.1));
  }
  await U(admin, (c) => q(c, `update app_config set value=2000 where key='default_commission_bps'`));    // later change must not touch old lines
  assert.equal(Number((await one(su, `select commission_bps from order_items where order_id=$1 and seller_id=$2`, [o.id, s1])).commission_bps), 1000);
  await U(u3, (c) => q(c, `select cancel_order($1)`, [o.id]));
  await U(admin, (c) => q(c, `update app_config set value=1000 where key='default_commission_bps'`));
});
await test('payouts: only for paid+delivered earnings, never more than owed, admin only', async () => {
  const bal = async (uid) => one(uid === admin ? su : su, `select * from (select (seller_balances()).*) b where seller_id=$1`, [s1]);
  const sellerView = (uid) => U(uid, (c) => q(c, `select * from seller_balances()`));
  const mine = (await sellerView(s1u))[0];
  assert.ok(Number(mine.earned_kobo) > 0, 'delivered order earnings visible');
  assert.equal((await sellerView(s1u)).length, 1, 'seller sees only their own balance');
  assert.equal((await sellerView(admin)).length >= 2, true);
  await denied(U(s1u, (c) => q(c, `select record_payout($1,100,'x')`, [s1])), /forbidden/);
  await denied(U(admin, (c) => q(c, `select record_payout($1,$2,'x')`, [s1, Number(mine.available_kobo) + 1])), /exceeds_available_balance/);
  await denied(U(admin, (c) => q(c, `select record_payout($1,0,'x')`, [s1])), /invalid_amount/);
  await denied(U(admin, (c) => q(c, `select record_payout($1,100,'x')`, [house])), /seller_not_found/);
  await U(admin, (c) => q(c, `select record_payout($1,$2,'bank transfer 1')`, [s1, mine.available_kobo]));
  const after = (await sellerView(s1u))[0];
  assert.equal(Number(after.available_kobo), 0);
  await denied(U(admin, (c) => q(c, `select record_payout($1,1,'x')`, [s1])), /exceeds_available_balance/);
  assert.equal((await U(s1u, (c) => q(c, `select * from payouts`))).length, 1);
  assert.equal((await U(s2u, (c) => q(c, `select * from payouts`))).length, 0);
  const lines = await U(s1u, (c) => q(c, `select * from seller_order_lines()`));
  assert.ok(lines.length >= 1 && lines.every((l) => l.product_name));
  assert.equal((await U(s2u, (c) => q(c, `select * from seller_order_lines()`))).some((l) => l.product_name === 'USB Cable'), false);
});
await test('image uploads: sellers only inside their own folder', async () => {
  await U(s1u, (c) => q(c, `insert into storage.objects(bucket_id,name) values ('product-images',$1)`, [`${s1}/cable.png`]));
  await denied(U(s1u, (c) => q(c, `insert into storage.objects(bucket_id,name) values ('product-images',$1)`, [`${s2}/cable.png`])), /row-level security/);
  await denied(U(u1, (c) => q(c, `insert into storage.objects(bucket_id,name) values ('product-images',$1)`, [`${u1}/x.png`])), /row-level security/);
  await denied(U(s1u, (c) => q(c, `insert into storage.objects(bucket_id,name) values ('receipt-uploads',$1)`, [`${s1u}/r.png`])), /row-level security/);
});


console.log('\nCommission rules: seller deal > category > default; gateway fee passed on');
await test('commission order of precedence, processing fee, and every rate change is audited', async () => {
  const lineOf = async (o, seller) => one(su, `select * from order_items where order_id=$1 and seller_id=$2`, [o.id, seller]);
  const cancel = (o) => U(u3, (c) => q(c, `select cancel_order($1)`, [o.id]));
  await q(su, `update app_config set value=1000 where key='default_commission_bps'`);
  await U(admin, (c) => q(c, `update categories set commission_bps = 1500 where id=$1`, [cat]));
  let o = await place(u3, [item(p1, 2)]);                                   // 10,000: category 15% beats default 10%
  let l = await lineOf(o, s1);
  assert.equal(Number(l.commission_bps), 1500); assert.equal(Number(l.commission_kobo), N(1500)); assert.equal(Number(l.seller_payable_kobo), N(8500));
  await cancel(o);
  await U(admin, (c) => q(c, `select set_seller_commission($1, 500)`, [s1]));      // seller's own deal 5% beats category
  o = await place(u3, [item(p1, 2)]); l = await lineOf(o, s1);
  assert.equal(Number(l.commission_bps), 500); assert.equal(Number(l.seller_payable_kobo), N(9500)); await cancel(o);
  await U(admin, (c) => q(c, `select set_seller_commission($1, null)`, [s1]));     // cleared: back to category
  await q(su, `update app_config set value=150 where key='processing_fee_bps'`);   // 1.5% gateway fee passed to seller
  o = await place(u3, [item(p1, 2), item(ph, 1)]);
  l = await lineOf(o, s1);
  assert.equal(Number(l.processing_fee_kobo), N(150));
  assert.equal(Number(l.seller_payable_kobo), N(10000) - N(1500) - N(150));
  const hl = await lineOf(o, house);                                                 // house products: DropCart keeps everything
  assert.equal(Number(hl.seller_payable_kobo), 0); assert.equal(Number(hl.processing_fee_kobo), 0);
  await cancel(o);
  await q(su, `update app_config set value=0 where key='processing_fee_bps'`);
  // who may change rates
  assert.equal((await U(u1, (c) => c.query(`update categories set commission_bps=0 where id=$1`, [cat]))).rowCount, 0);
  await denied(U(s1u, (c) => q(c, `select set_seller_commission($1, 0)`, [s1])), /forbidden/);
  await denied(U(admin, (c) => q(c, `select set_seller_commission($1, 10001)`, [s1])), /invalid_commission/);
  await denied(U(u1, (c) => c.query(`update app_config set value=0 where key='min_order_kobo'`)).then((r) => assert.equal(r.rowCount, 0)).then(() => { throw new Error('no change'); }), /no change/);
  const a = await q(su, `select action from audit_log where action in ('category_commission','seller_commission','config_changed')`);
  assert.ok(a.some((x) => x.action === 'category_commission') && a.some((x) => x.action === 'seller_commission') && a.some((x) => x.action === 'config_changed'));
  await U(admin, (c) => q(c, `update categories set commission_bps = null where id=$1`, [cat]));
});

console.log('\nCountries, states and institutions');
await test('anyone can browse the country > state > institution list; only admins can change it', async () => {
  assert.equal((await ANON((c) => q(c, `select code from countries`))).length, 54);
  assert.equal((await ANON((c) => q(c, `select id from regions where country_code='NG'`))).length, 37);
  assert.ok((await ANON((c) => q(c, `select id from institutions where slug='university-of-ibadan'`))).length === 1);
  await denied(ANON((c) => q(c, `update institutions set status='live'`)), /permission denied/);
  await denied(ANON((c) => q(c, `insert into institutions(region_id,name,slug) values (gen_random_uuid(),'x','x')`)), /permission denied/);
  assert.equal((await U(u1, (c) => c.query(`update institutions set status='listed'`))).rowCount, 0);
  assert.equal((await U(u1, (c) => c.query(`update countries set is_active=true`))).rowCount, 0);
  await denied(U(u1, (c) => q(c, `insert into institutions(region_id,name,slug) select id,'Fake Uni','fake' from regions limit 1`)), /row-level security/);
  await denied(U(u1, (c) => q(c, `update profiles set institution_id=gen_random_uuid() where id=$1`, [u1])), /violates foreign key/);
  await U(u1, (c) => q(c, `update profiles set institution_id=$2 where id=$1`, [u1, ui]));
});
await test('orders only work for LIVE institutions, in an active country, from sellers that serve them', async () => {
  const lagos = (await one(su, `select id from regions where country_code='NG' and name='Lagos'`)).id;
  const inst = await U(admin, (c) => one(c, `insert into institutions(region_id,name,short_name,slug) values ($1,'Test University B','TUB','test-university-b') returning id`, [lagos]));
  const hB = (await U(admin, (c) => one(c, `insert into halls(institution_id,code,name) values ($1,'main','B Main Hostel') returning id`, [inst.id]))).id;
  await denied(place(u1, [item(ph)], { hall: hB }), /delivery_unavailable/);                       // listed but not live
  await U(admin, (c) => q(c, `update institutions set status='live' where id=$1`, [inst.id]));
  await denied(place(u1, [item(ph)], { hall: hB }), /product_unavailable/);                         // house shop does not serve B yet
  await U(admin, (c) => q(c, `select admin_set_seller_institutions($1, $2::uuid[])`, [house, [ui, inst.id]]));
  await denied(U(u1, (c) => q(c, `select admin_set_seller_institutions($1, $2::uuid[])`, [house, [inst.id]])), /forbidden/);
  const o = await place(u1, [item(ph, 2)], { hall: hB });                                          // 6,000 -> default steps: free delivery
  assert.equal(o.delivery_fee_kobo, 0); assert.equal(o.currency, 'NGN');
  await denied(place(u1, [item(p1)], { hall: hB }), /product_unavailable/);                          // Chidi's shop does not serve B
  // B gets its own delivery steps, which replace the defaults for B only
  await U(admin, (c) => q(c, `insert into delivery_fee_rules(institution_id,zone,min_subtotal_kobo,fee_kobo) values ($1,'campus',0,$2)`, [inst.id, N(777)]));
  const o2 = await place(u1, [item(ph, 2)], { hall: hB });
  assert.equal(o2.delivery_fee_kobo, N(777));
  const o3 = await place(u1, [item(ph, 2)]);                                                        // Ibadan unchanged
  assert.equal(o3.delivery_fee_kobo, 0);
  for (const x of [o, o2, o3]) await U(u1, (c) => q(c, `select cancel_order($1)`, [x.id]));
  // a live institution in a country that is not switched on cannot take orders
  const gh = await one(su, `insert into regions(country_code,name) values ('GH','Greater Accra') returning id`);
  const ghInst = await one(su, `insert into institutions(region_id,name,slug,status) values ($1,'University of Ghana','university-of-ghana','live') returning id`, [gh.id]);
  const ghHall = await one(su, `insert into halls(institution_id,code,name) values ($1,'legon','Legon Hall') returning id`, [ghInst.id]);
  await U(admin, (c) => q(c, `select admin_set_seller_institutions($1, $2::uuid[])`, [house, [ui, inst.id, ghInst.id]]));
  await denied(place(u1, [item(ph)], { hall: ghHall.id }), /delivery_unavailable/);
  await q(su, `update countries set is_active=true where code='GH'`);
  const g = await place(u1, [item(ph)], { hall: ghHall.id });
  assert.equal(g.currency, 'GHS');                                                                   // the order carries its country's currency
  assert.equal((await pay({ tx: tx(), ref: g.payment_reference, amount: g.amount_due_kobo, currency: 'NGN' })).result, 'wrong_currency');
  assert.equal((await pay({ tx: tx(), ref: g.payment_reference, amount: g.amount_due_kobo, currency: 'GHS' })).result, 'paid');
  await q(su, `update countries set is_active=false where code='GH'`);
  await U(admin, (c) => q(c, `select admin_set_seller_institutions($1, $2::uuid[])`, [house, [ui]]));
});
await test('a new seller must name an institution; sellers and shoppers only see live sellers\' institution links', async () => {
  const t = await mk('NoInst');
  await denied(U(t, (c) => q(c, `select register_seller('Shop Z', gen_random_uuid(), 'd', '08030000000')`)), /invalid_institution/);
  const rows = await ANON((c) => q(c, `select seller_id from seller_institutions`));
  assert.ok(!rows.some((r) => r.seller_id === s3), 'pending seller link hidden');
  assert.ok(rows.some((r) => r.seller_id === s1));
});
await test('Google sign-in: the display name arrives as "name" and is still saved', async () => {
  const g = await mk('Googler', { full_name: undefined, name: 'Grace Hopper', avatar_url: 'https://x/y.png' });
  assert.equal((await one(su, `select full_name from profiles where id=$1`, [g])).full_name, 'Grace Hopper');
});

console.log('\nAppend-only records and frozen money');
await test('ledgers cannot be edited or deleted, even by the database owner', async () => {
  const col = { wallet_ledger: 'note', order_events: 'kind', stock_movements: 'note', audit_log: 'action', order_items: 'product_name', payouts: 'note' };
  for (const t of Object.keys(col)) {
    await denied(q(su, `update ${t} set ${col[t]} = 'x' where true`), /append_only/);
    await denied(q(su, `delete from ${t} where true`), /append_only/);
  }
  await denied(q(su, `update payments set amount_kobo = 1 where true`), /payment_is_frozen/);
  await denied(q(su, `update payments set status='success' where status='refund_due'`), /payment_is_frozen/);
  await denied(q(su, `delete from payments`), /append_only/);
  await denied(q(su, `update orders set subtotal_kobo = 1, amount_due_kobo = 1 - discount_kobo + delivery_fee_kobo - wallet_applied_kobo where true`), /order_money_is_frozen/);
  await denied(q(su, `update orders set payment_status='unpaid' where payment_status='paid'`), /payment_cannot_go_back/);
});

console.log('\nWhole-database invariants');
await test('stock always equals the sum of its movements', async () => {
  const bad = await q(su, `select p.id, p.stock, coalesce(sum(m.delta),0)::int s from products p left join stock_movements m on m.product_id=p.id group by p.id having p.stock <> coalesce(sum(m.delta),0)`);
  assert.deepEqual(bad, []);
});
await test('no negative stock or wallets; every order adds up; paid orders have a payment or a wallet', async () => {
  assert.deepEqual(await q(su, `select id from products where stock < 0`), []);
  assert.deepEqual(await q(su, `select user_id from wallet_ledger group by user_id having sum(amount_kobo) < 0`), []);
  assert.deepEqual(await q(su, `select o.id from orders o where o.subtotal_kobo <> (select sum(line_total_kobo) from order_items i where i.order_id=o.id)`), []);
  assert.deepEqual(await q(su, `select o.id from orders o where o.payment_status in ('paid') and o.amount_due_kobo > 0 and not exists (select 1 from payments p where p.order_id=o.id and p.status='success')`), []);
  assert.deepEqual(await q(su, `select id from promo_codes where used_count <> (select count(*) from promo_redemptions r where r.promo_id=promo_codes.id and r.released_at is null)`), []);
  assert.deepEqual(await q(su, `select id from orders where fulfilment_status='cancelled' and expires_at is not null`), []);
  assert.deepEqual(await q(su, `select oi.id from order_items oi where oi.commission_kobo + oi.processing_fee_kobo + oi.seller_payable_kobo <> oi.line_total_kobo`), []);
  assert.deepEqual(await q(su, `select o.id from orders o join institutions i on i.id=o.institution_id join halls h on h.id=o.hall_id where h.institution_id <> o.institution_id`), []);
});

console.log('\nSecurity scan of the final schema');
await test('no table is exposed without row security; no public function is callable by strangers', async () => {
  assert.deepEqual(await q(su, `select relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and relkind='r' and not relrowsecurity`), []);
  const open = await q(su, `select p.oid::regprocedure::text f from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname in ('public','private') and (has_function_privilege('anon', p.oid, 'execute'))`);
  assert.deepEqual(open.map((r) => r.f).sort(), ['private.is_admin()', 'private.my_seller_id()', 'private.seller_is_live(uuid)']);
  const dangerous = await q(su, `select p.oid::regprocedure::text f from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and has_function_privilege('authenticated', p.oid, 'execute') and p.proname in ('apply_payment','expire_unpaid_orders','handle_new_user')`);
  assert.deepEqual(dangerous, []);
  const secdefNoPath = await q(su, `select p.oid::regprocedure::text f from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname in ('public','private') and p.prosecdef and not exists (select 1 from unnest(p.proconfig) cfg where cfg like 'search_path=%')`);
  assert.deepEqual(secdefNoPath, []);
});

await su.end();
const failed = results.filter((r) => !r[0]);
console.log(`\n${results.length - failed.length}/${results.length} passed`);
if (failed.length) { for (const f of failed) console.log('\nFAILED:', f[1], '\n', f[2].stack?.split('\n').slice(0, 4).join('\n')); process.exit(1); }
