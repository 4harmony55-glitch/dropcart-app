'use client';
import Link from 'next/link';
import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react';
import { useRouter } from 'next/navigation';
import { createClient } from '@/lib/supabase/browser';
import { useCart, useCartLines } from '@/lib/cart';
import { estimateDeliveryFee } from '@/lib/delivery';
import { friendlyError } from '@/lib/errors';
import { naira } from '@/lib/format';
import type { FeeRule, HallOption } from '@/lib/types';

type Props = {
  halls: HallOption[];
  rules: FeeRule[];
  initial: { name: string; phone: string; hallId: string };
  walletKobo: number;
};

export default function CheckoutForm({ halls, rules, initial, walletKobo }: Props) {
  const router = useRouter();
  const { clear } = useCart();
  const { lines, subtotal, loading, notice } = useCartLines();

  const [hallId, setHallId] = useState(halls.some((h) => h.id === initial.hallId) ? initial.hallId : '');
  const [address, setAddress] = useState('');
  const [name, setName] = useState(initial.name);
  const [phone, setPhone] = useState(initial.phone);
  const [note, setNote] = useState('');
  const [promoInput, setPromoInput] = useState('');
  const [promo, setPromo] = useState<{ code: string; discount: number } | null>(null);
  const [promoMsg, setPromoMsg] = useState('');
  const [useWallet, setUseWallet] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // A fresh idempotency key whenever the order details change, so a double tap never creates two orders
  // but a changed cart is never mistaken for the old one.
  const keyRef = useRef('');
  const signature = JSON.stringify([lines.map((l) => [l.product.id, l.qty]), hallId, promo?.code, useWallet]);
  useEffect(() => {
    keyRef.current = crypto.randomUUID();
  }, [signature]);

  useEffect(() => {
    setPromo(null);
    setPromoMsg('');
  }, [subtotal]);

  const hall = halls.find((h) => h.id === hallId);
  const discount = Math.min(promo?.discount ?? 0, subtotal);
  const net = subtotal - discount;
  const fee = hall ? estimateDeliveryFee(rules, hall.institution_id, hall.zone, net) : null;
  const grand = net + (fee ?? 0);
  const wallet = useWallet ? Math.min(walletKobo, grand) : 0;
  const due = grand - wallet;

  const grouped = useMemo(() => {
    const m = new Map<string, HallOption[]>();
    halls.forEach((h) => m.set(h.institution_name, [...(m.get(h.institution_name) ?? []), h]));
    return [...m.entries()];
  }, [halls]);

  async function applyPromo() {
    const code = promoInput.trim();
    if (!code) return;
    setPromoMsg('Checking…');
    const { data, error } = await createClient().rpc('validate_promo', { p_code: code, p_subtotal_kobo: subtotal });
    if (error || !data?.valid) {
      setPromo(null);
      setPromoMsg('That code is not valid for this order.');
    } else {
      setPromo({ code: code.toUpperCase(), discount: Number(data.discount_kobo) });
      setPromoMsg('Promo applied.');
    }
  }

  async function submit(e: FormEvent) {
    e.preventDefault();
    setError('');
    if (!hall) return setError('Please choose your hall.');
    setBusy(true);
    const supabase = createClient();
    const { data, error: err } = await supabase.rpc('place_order', {
      p_items: lines.map((l) => ({ product_id: l.product.id, qty: l.qty })),
      p_hall_id: hall.id,
      p_address: address,
      p_contact_name: name,
      p_contact_phone: phone,
      p_idempotency_key: keyRef.current,
      p_promo_code: promo?.code ?? null,
      p_use_wallet: useWallet,
      p_note: note.trim() || null,
    });
    if (err || !data?.id) {
      setError(friendlyError(err?.message));
      setBusy(false);
      return;
    }
    // Remember contact details for next time (best effort; the order is already safe).
    const { data: u } = await supabase.auth.getUser();
    if (u.user) {
      await supabase.from('profiles').update({ full_name: name.trim(), phone: phone.trim(), hall_id: hall.id, institution_id: hall.institution_id }).eq('id', u.user.id);
    }
    clear();
    router.push(`/orders/${data.id}`);
  }

  if (loading) return <p className="muted pad">Loading…</p>;
  if (lines.length === 0) {
    return (
      <section className="empty">
        <h1>Your cart is empty</h1>
        <p><Link href="/" className="btn primary">Start shopping</Link></p>
      </section>
    );
  }
  if (halls.length === 0) {
    return (
      <section className="empty">
        <h1>Delivery is not open yet</h1>
        <p className="muted">We are not delivering anywhere right now. Please check back soon.</p>
      </section>
    );
  }

  return (
    <form className="checkout" onSubmit={submit}>
      <div className="cform">
        <h1>Checkout</h1>
        {notice && <p className="note">{notice}</p>}

        <h2>Delivery</h2>
        <label className="field">
          <span>Your hall</span>
          <select required value={hallId} onChange={(e) => setHallId(e.target.value)}>
            <option value="">Choose your hall…</option>
            {grouped.map(([inst, hs]) => (
              <optgroup key={inst} label={inst}>
                {hs.map((h) => <option key={h.id} value={h.id}>{h.name}</option>)}
              </optgroup>
            ))}
          </select>
        </label>
        <label className="field">
          <span>Room number or landmark</span>
          <input required minLength={3} maxLength={300} value={address} onChange={(e) => setAddress(e.target.value)} placeholder="e.g. Block B, Room 14" />
        </label>
        <label className="field">
          <span>Name for the delivery</span>
          <input required minLength={2} maxLength={100} value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" />
        </label>
        <label className="field">
          <span>Phone number</span>
          <input required type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} autoComplete="tel" placeholder="080…" />
        </label>
        <label className="field">
          <span>Note for the rider (optional)</span>
          <input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>

        <h2>Promo code</h2>
        <div className="promo">
          <input value={promoInput} onChange={(e) => setPromoInput(e.target.value)} placeholder="Enter code" aria-label="Promo code" />
          <button type="button" className="btn" onClick={applyPromo}>Apply</button>
        </div>
        {promoMsg && <p className={promo ? 'ok' : 'muted'} role="status">{promoMsg}</p>}

        {walletKobo > 0 && (
          <label className="check">
            <input type="checkbox" checked={useWallet} onChange={(e) => setUseWallet(e.target.checked)} />
            Use my wallet balance ({naira(walletKobo)})
          </label>
        )}
      </div>

      <aside className="summary">
        <h2>Order summary</h2>
        <ul className="mini">
          {lines.map((l) => (
            <li key={l.product.id}><span>{l.qty} × {l.product.name}</span><span>{naira(l.lineKobo)}</span></li>
          ))}
        </ul>
        <p><span>Subtotal</span><span>{naira(subtotal)}</span></p>
        {discount > 0 && <p className="ok"><span>Promo</span><span>−{naira(discount)}</span></p>}
        <p><span>Delivery</span><span>{!hall ? 'Choose a hall' : fee === null ? 'Unavailable' : fee === 0 ? 'Free' : naira(fee)}</span></p>
        {wallet > 0 && <p><span>Wallet</span><span>−{naira(wallet)}</span></p>}
        <p className="total"><span>To pay</span><strong>{naira(due)}</strong></p>
        <p className="muted small">Final prices are confirmed by DropCart when you place the order.</p>
        {error && <p className="err" role="alert">{error}</p>}
        <button className="btn primary wide" type="submit" disabled={busy || !hall || fee === null}>
          {busy ? 'Placing order…' : 'Place order'}
        </button>
      </aside>
    </form>
  );
}
