# ISTH Business Management System

A source-based React and Supabase workspace for ISTH Fragrance. Currency values are represented in integer paise, and the database is the source of truth for stock and finalized invoices.

## Run locally

1. Install dependencies with `pnpm install`.
2. Copy `.env.example` to `.env.local` and set the Supabase project URL and anon/publishable key.
3. Run `pnpm dev`.

Never put a Supabase service-role key in a browser environment. The application uses the authenticated user's publishable key and server-side row-level security policies.

## GitHub Pages deployment

`.github/workflows/pages.yml` builds the Vite app for the `/Calculator/` project-site path and deploys `dist/` to GitHub Pages. In the repository's **Settings → Secrets and variables → Actions → Variables**, define `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` using the Supabase project URL and its publishable key. These are frontend configuration values; never use a service-role key. If either variable is missing, the deployed app shows a setup message instead of connecting to Supabase.

## Database

The additive migration in `supabase/migrations/20261229141705_business_operations_foundation.sql` extends the existing `products`, `invoices`, `invoice_lines`, and `business_settings` schema. It adds customers, product variants, suppliers, purchase orders/receipts, weighted-average inventory cost, stock movements, expenses, payments, accounting entries, audit records, idempotency, owner-gated RLS, and transactional sale/stock RPCs. Follow-up migrations explicitly restrict table grants and revoke anonymous execution of business RPCs; authenticated users retain only the direct writes needed by the current UI, while financial ledgers are read-only outside trusted functions.

The connected Supabase project is `dhanishthaa's Invoice Project` (`jsrskcoarlkxxtfbozpg`). The migration is intended for that project and does not drop existing tables or data. Admin access is gated by the existing active `admin_profiles` or `owner_access` rows. If no active admin mapping exists for the owner's Supabase Auth account, add it through a trusted administrative channel; do not make signup automatically grant admin rights.

## Security status

See the [security implementation status](docs/security/SECURITY_STATUS.md) and [verified RLS policy matrix](docs/security/RLS_POLICY_MATRIX.md). They distinguish controls verified in the live project from items that still require staging tests or provider-side configuration.

## Existing invoice generator

`legacy/Calculatorrr/` preserves the supplied ZIP build, including its ISTH-branded invoice template, fonts, logo, PDF assets, and original compiled React/Vite bundles. The ZIP contained only compiled assets, not source code. Its key existing behaviors were reviewed: B2B/D2C price selection, catalogue editing, owner sign-in, invoice history, UPI QR, and a branded PDF limited to ten line items. The new app reuses the branding assets and offers the transactional data path; the legacy build remains available for reference and continuity.

## Financial and inventory behavior

- INR amounts are persisted as integer paise.
- Sale finalization locks variant rows, validates available stock, calculates discounts, allocates order-level discount across lines, snapshots unit cost, records movements/payments, and finalizes the invoice atomically.
- Duplicate submissions are protected by an idempotency key.
- Direct changes to stock quantities/cost are blocked; use `adjust_inventory` or `receive_purchase_line`.
- Weighted-average costing is active. FIFO is not enabled in this foundation.
- Finalized invoice headers and lines are immutable. A controlled cancellation/credit-note workflow still needs to be implemented before those operations are available.

## Current status and limitations

This is a working foundation and core operations slice, not yet the complete enterprise scope described in the master prompt. The current UI covers authentication, overview, inventory, billing, sales, expenses, and customers. Supplier purchase entry/receipts, supplier payment settlement, cancellation/refunds, double-entry posting/financial statements, advanced report exports, PDF invoice rendering from the legacy template, AI assistant, backup/restore, role granularity, and broad test coverage remain follow-on work. No reports of those functions should be treated as complete.

## Tests

`pnpm test` runs unit tests for decimal-safe calculations and discount allocation. `pnpm build` type-checks and bundles the frontend.
