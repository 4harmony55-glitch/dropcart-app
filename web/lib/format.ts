const whole = new Intl.NumberFormat('en-NG', { style: 'currency', currency: 'NGN', maximumFractionDigits: 0 });
const cents = new Intl.NumberFormat('en-NG', { style: 'currency', currency: 'NGN', minimumFractionDigits: 2 });

/** Money is stored in kobo (integers). Show naira, with kobo only when needed. */
export function naira(kobo: number): string {
  return kobo % 100 === 0 ? whole.format(kobo / 100) : cents.format(kobo / 100);
}

export const PAYMENT_LABEL: Record<string, string> = {
  unpaid: 'Awaiting payment',
  paid: 'Paid',
  refund_due: 'Refund pending',
  refunded: 'Refunded',
};

export const FULFILMENT_LABEL: Record<string, string> = {
  placed: 'Order placed',
  confirmed: 'Confirmed',
  preparing: 'Being prepared',
  out_for_delivery: 'Out for delivery',
  delivered: 'Delivered',
  cancelled: 'Cancelled',
};

export function isUuid(v: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
}

/** Only allow redirects back into this site. */
export function safeNext(v: string | null | undefined): string {
  return v && v.startsWith('/') && !v.startsWith('//') ? v : '/';
}
