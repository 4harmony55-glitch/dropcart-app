'use client';
import { useCart } from '@/lib/cart';

export default function CartCount() {
  const { count, ready } = useCart();
  if (!ready || count === 0) return null;
  return <span className="badge" aria-label={`${count} items in cart`}>{count}</span>;
}
