import Link from 'next/link';
import { notFound, redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { FULFILMENT_LABEL, PAYMENT_LABEL, isUuid, naira } from '@/lib/format';

export const metadata = { title: 'Order' };

type Order = {
  id: string; order_no: string; payment_status: string; fulfilment_status: string; payment_reference: string;
  subtotal_kobo: number; discount_kobo: number; delivery_fee_kobo: number; wallet_applied_kobo: number; amount_due_kobo: number;
  expires_at: string | null; delivery_address: string; created_at: string;
  order_items: { product_name: string; quantity: number; unit_price_kobo: number; line_total_kobo: number }[];
};

export default async function OrderPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!isUuid(id)) notFound();
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect(`/login?next=/orders/${id}`);

  const { data } = await supabase
    .from('orders')
    .select('id,order_no,payment_status,fulfilment_status,payment_reference,subtotal_kobo,discount_kobo,delivery_fee_kobo,wallet_applied_kobo,amount_due_kobo,expires_at,delivery_address,created_at,order_items(product_name,quantity,unit_price_kobo,line_total_kobo)')
    .eq('id', id)
    .eq('user_id', user.id)
    .maybeSingle();
  const o = data as unknown as Order | null;
  if (!o) notFound();

  const cancelled = o.fulfilment_status === 'cancelled';
  const needsPayment = o.payment_status === 'unpaid' && !cancelled;
  const by = o.expires_at ? new Date(o.expires_at).toLocaleTimeString('en-NG', { timeZone: 'Africa/Lagos', hour: '2-digit', minute: '2-digit' }) : null;

  return (
    <section className="order">
      <p className="crumbs"><Link href="/orders">← My orders</Link></p>
      <h1>Order {o.order_no}</h1>
      <p>
        <span className={`pill ${cancelled ? 'cancelled' : o.payment_status}`}>{cancelled ? 'Cancelled' : PAYMENT_LABEL[o.payment_status]}</span>{' '}
        <span className="muted">{FULFILMENT_LABEL[o.fulfilment_status]}</span>
      </p>

      {needsPayment && (
        <div className="paybox">
          <h2>Pay {naira(o.amount_due_kobo)}</h2>
          {by && <p>Please pay before {by} or the order is released automatically.</p>}
          <button className="btn primary" disabled>Pay now (coming soon)</button>
          <p className="muted small">Online payment is being connected and is not live yet, so nothing is charged. Your reference is {o.payment_reference}.</p>
        </div>
      )}

      <ul className="mini boxed">
        {o.order_items.map((i, k) => (
          <li key={k}><span>{i.quantity} × {i.product_name}</span><span>{naira(i.line_total_kobo)}</span></li>
        ))}
      </ul>
      <div className="summary static">
        <p><span>Subtotal</span><span>{naira(o.subtotal_kobo)}</span></p>
        {o.discount_kobo > 0 && <p><span>Promo</span><span>−{naira(o.discount_kobo)}</span></p>}
        <p><span>Delivery</span><span>{o.delivery_fee_kobo === 0 ? 'Free' : naira(o.delivery_fee_kobo)}</span></p>
        {o.wallet_applied_kobo > 0 && <p><span>Wallet</span><span>−{naira(o.wallet_applied_kobo)}</span></p>}
        <p className="total"><span>To pay</span><strong>{naira(o.amount_due_kobo)}</strong></p>
      </div>
      <p className="muted">Delivering to: {o.delivery_address}</p>
    </section>
  );
}
