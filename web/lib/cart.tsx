'use client';

import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import { createClient } from '@/lib/supabase/browser';
import { isUuid } from '@/lib/format';
import type { CartProduct } from '@/lib/types';

type Item = { id: string; qty: number };

type CartCtx = {
  items: Item[];
  ready: boolean;
  count: number;
  add: (id: string, qty: number, max: number) => void;
  setQty: (id: string, qty: number) => void;
  remove: (id: string) => void;
  clear: () => void;
};

const KEY = 'dropcart.cart.v1';
const Ctx = createContext<CartCtx | null>(null);

function valid(x: unknown): x is Item {
  const i = x as Item;
  return !!i && typeof i.id === 'string' && isUuid(i.id) && Number.isInteger(i.qty) && i.qty >= 1 && i.qty <= 99;
}

export function CartProvider({ children }: { children: ReactNode }) {
  const [items, setItems] = useState<Item[]>([]);
  const [ready, setReady] = useState(false);

  useEffect(() => {
    try {
      const raw = localStorage.getItem(KEY);
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) setItems(parsed.filter(valid));
      }
    } catch {
      // storage unavailable: the cart simply starts empty
    }
    setReady(true);
  }, []);

  useEffect(() => {
    if (!ready) return;
    try {
      localStorage.setItem(KEY, JSON.stringify(items));
    } catch {
      // ignore
    }
  }, [items, ready]);

  const add = useCallback((id: string, qty: number, max: number) => {
    setItems((prev) => {
      const existing = prev.find((i) => i.id === id);
      const next = Math.min((existing?.qty ?? 0) + qty, max, 99);
      if (next < 1) return prev;
      return existing ? prev.map((i) => (i.id === id ? { ...i, qty: next } : i)) : [...prev, { id, qty: next }];
    });
  }, []);
  const setQty = useCallback((id: string, qty: number) => {
    setItems((prev) => prev.map((i) => (i.id === id ? { ...i, qty: Math.max(1, Math.min(qty, 99)) } : i)));
  }, []);
  const remove = useCallback((id: string) => setItems((prev) => prev.filter((i) => i.id !== id)), []);
  const clear = useCallback(() => setItems([]), []);

  const value = useMemo<CartCtx>(
    () => ({ items, ready, count: items.reduce((n, i) => n + i.qty, 0), add, setQty, remove, clear }),
    [items, ready, add, setQty, remove, clear],
  );
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export function useCart(): CartCtx {
  const ctx = useContext(Ctx);
  if (!ctx) throw new Error('useCart must be used inside CartProvider');
  return ctx;
}

export type CartLine = { product: CartProduct; qty: number; lineKobo: number };

/** Cart items joined with fresh product data. Prices here are for display; the database re-prices at checkout. */
export function useCartLines() {
  const { items, ready, setQty, remove } = useCart();
  const [products, setProducts] = useState<Record<string, CartProduct>>({});
  const [loaded, setLoaded] = useState(false);
  const [notice, setNotice] = useState('');
  const key = items.map((i) => i.id).sort().join(',');

  useEffect(() => {
    if (!ready) return;
    if (!key) {
      setProducts({});
      setLoaded(true);
      return;
    }
    let cancelled = false;
    createClient()
      .from('products')
      .select('id,name,price_kobo,stock,status,product_images(url,sort_order)')
      .in('id', key.split(','))
      .then(({ data }) => {
        if (cancelled) return;
        const map: Record<string, CartProduct> = {};
        ((data ?? []) as unknown as CartProduct[]).forEach((p) => (map[p.id] = p));
        setProducts(map);
        setLoaded(true);
      });
    return () => {
      cancelled = true;
    };
  }, [ready, key]);

  // Keep the cart honest: drop items that are gone or sold out, and trim quantities to what is in stock.
  useEffect(() => {
    if (!loaded) return;
    let changed = false;
    items.forEach((i) => {
      const p = products[i.id];
      if (!p || p.status !== 'active' || p.stock < 1) {
        remove(i.id);
        changed = true;
      } else if (i.qty > p.stock) {
        setQty(i.id, p.stock);
        changed = true;
      }
    });
    if (changed) setNotice('We updated your cart because some items changed or sold out.');
  }, [loaded, products, items, remove, setQty]);

  const lines: CartLine[] = items.flatMap((i) => {
    const p = products[i.id];
    return p ? [{ product: p, qty: i.qty, lineKobo: p.price_kobo * i.qty }] : [];
  });
  const subtotal = lines.reduce((n, l) => n + l.lineKobo, 0);
  return { lines, subtotal, loading: !ready || (!loaded && items.length > 0), notice };
}
