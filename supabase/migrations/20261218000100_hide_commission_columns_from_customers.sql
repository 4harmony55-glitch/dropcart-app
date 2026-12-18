-- Customers (and shops/riders) may read the lines of orders they are allowed to see, but not what DropCart
-- earns or what the shop is paid. Those columns are only reachable through admin / seller functions.
revoke select on public.order_items from authenticated;
grant select (id, order_id, product_id, seller_id, product_name, unit_price_kobo, quantity, line_total_kobo)
  on public.order_items to authenticated;
