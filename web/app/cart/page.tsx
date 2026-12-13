'use client';
import Link from 'next/link';
import { useCart, useCartLines } from '@/lib/cart';
import { firstImage } from '@/lib/types';
import { naira } from '@/lib/format';

export default function CartPage() {
  const { setQty, remove } = useCart();
  const { lines, subtotal, loading, notice } = useCartLines();

  if (loading) return <p className="muted pad">Loading your cart…</p>;
  if (lines.length === 0) {
    return (
      <section className="empty">
        <h1>Your cart is empty</h1>
        {notice && <p className="muted">{notice}</p>}
        <p><Link href="/" className="btn primary">Start shopping</Link></p>
      </section>
    );
  }
  return (
    <section>
      <h1>Your cart</h1>
      {notice && <p className="note">{notice}</p>}
      <ul className="lines">
        {lines.map(({ product: p, qty, lineKobo }) => {
          const img = firstImage(p.product_images);
          return (
            <li key={p.id} className="line">
              <Link href={`/product/${p.id}`} className="lthumb">{img ? <img src={img} alt="" /> : <div className="noimg">No photo</div>}</Link>
              <div className="lbody">
                <Link href={`/product/${p.id}`} className="lname">{p.name}</Link>
                <p className="muted">{naira(p.price_kobo)} each</p>
                <div className="lctl">
                  <label className="qty">
                    <span>Qty</span>
                    <select value={qty} onChange={(e) => setQty(p.id, Number(e.target.value))}>
                      {Array.from({ length: Math.min(p.stock, 10) }, (_, i) => i + 1).map((n) => <option key={n} value={n}>{n}</option>)}
                    </select>
                  </label>
                  <button className="linklike" onClick={() => remove(p.id)}>Remove</button>
                </div>
              </div>
              <strong className="ltotal">{naira(lineKobo)}</strong>
            </li>
          );
        })}
      </ul>
      <div className="summary">
        <p><span>Subtotal</span><strong>{naira(subtotal)}</strong></p>
        <p className="muted small">Delivery fee and promo codes are added at checkout.</p>
        <Link href="/checkout" className="btn primary wide">Go to checkout</Link>
      </div>
    </section>
  );
}
