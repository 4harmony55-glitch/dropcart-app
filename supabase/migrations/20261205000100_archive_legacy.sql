-- 0100  Archive the legacy tables.
-- Moves every legacy table out of the API-exposed `public` schema into `legacy`,
-- which no browser key can reach. This closes L-01..L-04 for the old data in one move
-- and frees the names `orders`, `products`, `promo_codes`, `reviews` for the new design.
-- Reversible: `alter table legacy.x set schema public`.
-- Run ONLY after the Apps Script web app is archived (it reads these tables as public.*).

create schema if not exists legacy;
revoke all on schema legacy from public;
revoke all on schema legacy from anon, authenticated;

do $$
declare
  t   text;
  pol record;
begin
  foreach t in array array[
    'users','sellers','admins','deliverers','orders','products','reviews',
    'promotions','promo_codes','push_tokens','support_queries',
    'notification_log','audit_logs'
  ]
  loop
    if to_regclass('public.' || t) is not null then
      -- old policies (some call public.has_role) are dead weight once locked
      for pol in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
        execute format('drop policy %I on public.%I', pol.policyname, t);
      end loop;
      execute format('alter table public.%I set schema legacy', t);
      execute format('revoke all on legacy.%I from anon, authenticated', t);
    end if;
  end loop;
end $$;

revoke all on all sequences in schema legacy from anon, authenticated;
comment on schema legacy is 'Archived pre-rebuild tables. Locked. Drop after the grace period.';
