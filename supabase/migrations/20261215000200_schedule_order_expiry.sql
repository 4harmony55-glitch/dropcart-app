-- Cancel orders that were not paid in time, every 5 minutes.
create extension if not exists pg_cron with schema pg_catalog;

select cron.schedule(
  'expire-unpaid-orders',
  '*/5 * * * *',
  $$select public.expire_unpaid_orders()$$
);
