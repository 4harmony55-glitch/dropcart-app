'use client';
import Link from 'next/link';
import { useState } from 'react';
import { useCart } from '@/lib/cart';

export default function AddToCart({ id, stock }: { id: string; stock: number }) {
  const { add } = useCart();
  const [qty, setQty] = useState(1);
  const [added, setAdded] = useState(false);
  const max = Math.min(stock, 99);

  if (stock < 1) return <button className="btn" disabled>Sold out</button>;
  return (
    <div className="buy">
      <label className="qty">
        <span>Qty</span>
        <select value={qty} onChange={(e) => { setQty(Number(e.target.value)); setAdded(false); }}>
          {Array.from({ length: Math.min(max, 10) }, (_, i) => i + 1).map((n) => (
            <option key={n} value={n}>{n}</option>
          ))}
        </select>
      </label>
      <button className="btn primary" onClick={() => { add(id, qty, max); setAdded(true); }}>
        Add to cart
      </button>
      {added && <p className="ok" role="status">Added. <Link href="/cart">View cart</Link></p>}
      {stock <= 5 && <p className="muted">Only {stock} left</p>}
    </div>
  );
}
