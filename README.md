# DropCart

Campus e-commerce platform by **Drop Inc**. Students order from campus sellers and get delivery to their hall. First campus: University of Ibadan.

## What is in this repo

| Folder | What it is |
| --- | --- |
| `supabase/migrations/` | The database: tables, security rules, money logic, starter data. Already applied to the live Supabase project. |
| `tests/` | Automated tests that run the database against a real Postgres (concurrency, payments, permissions). |
| `web/` | The website (Next.js + TypeScript): shop, product pages, cart, Google sign-in, checkout, order tracking. |

## Key design rules

- All money is stored as whole **kobo** (integers), never decimals.
- Prices, stock and order status are decided by the database, never by the browser.
- Payments are recorded only by the server (`apply_payment`), never by a signed-in user.
- Ledgers (wallet, order events, stock movements, audit log, payouts) are append-only.
- Sign-in is Google only. Roles (`admin`, `seller`, `deliverer`, `user`) are never taken from the sign-up form.

## Secrets (this repo is public)

Never commit passwords, API keys, the Supabase service-role key, the Google Client Secret, or payment-provider secrets. Real values go only in Vercel and Supabase settings. See `web/.env.example`.

## Run the website locally

```
cd web
cp .env.example .env.local     # then paste the Supabase anon (publishable) key
npm install
npm run dev
```

## Run the database tests

Needs a local Postgres 16. See `tests/harness.mjs` for the connection settings, then from the repo root:

```
npm install
node tests/acceptance.mjs
```

## Status

- Database: live and verified.
- Website: shop, cart and checkout built and click-tested against stand-in data. Google sign-in needs the Google Cloud setup (Client ID + secret in Supabase) before it works end to end.
- Payments: not connected yet (test mode comes first, live after business registration).
