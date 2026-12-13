const MESSAGES: Record<string, string> = {
  not_authenticated: 'Please sign in first.',
  too_many_unpaid_orders: 'You already have several unpaid orders. Pay for or cancel one first.',
  invalid_address: 'Please enter a delivery address (room number or landmark).',
  invalid_contact_name: 'Please enter your name.',
  invalid_contact_phone: 'Please enter a valid phone number.',
  delivery_unavailable: 'We cannot deliver to that location right now.',
  invalid_items: 'Something is wrong with your cart. Please review it.',
  product_unavailable: 'One of the items in your cart is no longer available.',
  insufficient_stock: 'One of the items does not have enough stock left.',
  invalid_promo: 'That promo code is not valid for this order.',
  below_minimum_order: 'Your order is below the minimum order amount.',
  invalid_idempotency_key: 'Something went wrong. Please try again.',
};

/** Database errors arrive as short codes. Turn them into plain sentences. */
export function friendlyError(message: string | undefined): string {
  if (!message) return 'Something went wrong. Please try again.';
  const code = Object.keys(MESSAGES).find((c) => message.includes(c));
  return code ? MESSAGES[code] : 'Something went wrong. Please try again.';
}
