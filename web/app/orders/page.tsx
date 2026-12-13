import Link from 'next/link';
import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { FULFILMENT_LABEL, PAYMENT_LABEL, naira } from '@/lib/format';

export const metadata = { title: 'My orders' };

type Row = { id: string; order_no: string; created_at: string; payment_status: string; fulfilment_status: string; amount_due_kobo: number; subtotal_kobo: number };

export default async function Orders() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect('/login?next=/orders');

  const { data } = await supabase
    .from('orders')
    .select('id,order_no,created_at,payment_status,fulfilment_status,amount_due_kobo,subtotal_kobo')
    .eq('user_id', user.id)
    .order('created_at', { ascending: false })
    .limit(50);
  const orders = (data ?? []) as Row[];

  if (orders.length === 0) {
    return (
      <section className="empty">
        <h1>No orders yet</h1>
        <p><Link href="/" className="btn primary">Start shopping</Link></p>
      </section>
    );
  }
  return (
    <section>
      <h1>My orders</h1>
      <ul className="olist">
        {orders.map((o) => (
          <li key={o.id}>
            <Link href={`/orders/${o.id}`} className="orow">
              <div>
                <strong>{o.order_no}</strong>
                <p className="muted small">{new Date(o.created_at).toLocaleString('en-NG', { timeZone: 'Africa/Lagos', dateStyle: 'medium', timeStyle: 'short' })}</p>
              </div>
              <div className="oright">
                <span className={`pill ${o.payment_status}`}>{o.fulfilment_status === 'cancelled' ? 'Cancelled' : PAYMENT_LABEL[o.payment_status] ?? o.payment_status}</span>
                <span className="muted small">{FULFILMENT_LABEL[o.fulfilment_status] ?? o.fulfilment_status}</span>
                <strong>{naira(o.subtotal_kobo)}</strong>
              </div>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}
