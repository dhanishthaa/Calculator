# ISTH Business Management System

A source-based React and Supabase workspace for ISTH Fragrance. Currency values are represented in integer paise, and the connected database remains the source of truth for stock, finalized invoices, payments, audit history, and invoice sequences.

## Run locally

1. Install dependencies with `pnpm install`.
2. Copy `.env.example` to `.env.local` and set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`.
3. Run `pnpm dev`.

Never put a Supabase service-role key in a browser environment. The application uses the authenticated user's publishable key and database-level row-level security.

## Database migration order

The repository uses additive, versioned migrations and does not reset or overwrite the connected business database:

1. `20261229141705_business_operations_foundation.sql` — products, invoices, customers, variants, inventory, purchases, expenses, payments, accounting records, audit records, RLS, and the original atomic sale engine.
2. `20261229142010_ledger_privilege_hardening.sql` — ledger grants and privilege restrictions.
3. `20261229142105_function_privilege_hardening.sql` — function execution hardening.
4. `20261229155950_controlled_backfill_guard.sql` — prerequisite guard for controlled historical metadata backfill.
5. `20261229160000_enterprise_controls.sql` — enterprise invoice metadata, financial-year/category sequences, record controls, roles, backup history, controlled finalization, cancellation, visibility, and the invoice register.
6. `20261229160500_security_followup.sql` — security-invoker invoice register, safe financial-year function search path, and client execute revocation for the internal allocator.

The connected project is `dhanishthaa's Invoice Project` (`jsrskcoarlkxxtfbozpg`). Existing invoices, products, and identifiers are preserved. The database must be inspected and migration status verified before applying these migrations to another environment.

## Security model

Authenticated access is mapped to explicit workspace roles: owner, administrator, billing staff, inventory manager, accountant, and read-only viewer. RLS protects financial records, role assignments, audit logs, sequences, record controls, and backup history. Finalized invoice and line writes are intended to pass through controlled RPCs; the browser never generates invoice numbers and never receives a service-role credential. The private `invoice-private-assets` storage bucket remains private.

The `invoice_register` view is security-invoker and anonymous SELECT is revoked. The internal `allocate_invoice_number(category, date)` function is not executable by clients; it is called by trusted database functions/triggers. Existing project-level security findings may still include inherited Supabase recommendations such as auth init-plan policy optimization and leaked-password protection configuration.

## Financial operations

- Amounts are persisted as integer paise.
- Indian financial years run from 1 April through 31 March. For example, 1 April 2026 is FY `26`.
- Category codes are `RT` Retail, `CG` Corporate Gifting, `EV` Event Gifting, `EX` Export, `SMP` Sample Orders, and `SH` Ship Pan India.
- Database-issued numbers use `ISTH-CATEGORY-FY/SEQUENCE`, such as `ISTH-RT-26/0001`.
- Sequences are atomic per financial year and category. Cancellation preserves the number and records the sequence event rather than reusing the number.
- Billing stores transaction/sale date, payment date, creation timestamp, modification timestamp, and historical-inventory handling separately.
- Finalization locks stock rows, validates availability, calculates discounts, allocates order-level discounts, snapshots cost, records stock/payment movements, and uses an idempotency key.
- Hide/presentation visibility is separate from report exclusion. Restore is reversible. Finalized records are cancelled through a controlled workflow rather than casually deleted.
- Weighted-average costing is active; FIFO is not enabled in this foundation.

## Application architecture

Supabase-specific reads and writes are centralized in `src/lib/repositories.ts`. Database-independent financial helpers are in `src/lib/money.ts` and `src/lib/enterprise.ts`. The UI includes Overview, Inventory, Billing, Sales Ledger, Financial Calendar, Reports, Expenses, Customers, and Settings/Data Management. This boundary makes a future PostgreSQL adapter or alternate repository practical without rewriting business calculations and page behavior.

## Portable export and restore safety

Owner-facing Settings supports complete JSON, XLSX, and ZIP exports. ZIP backups contain `metadata.json`, a README, and per-table JSON/CSV folders for products, variants, stock movements, invoices, lines, customers, suppliers, purchases, expenses, payments, accounting entries, sequence tables/events, audit logs, settings, categories, and record controls. Exports include archived and hidden data where the authenticated role can read it, record counts, application version, schema version, timestamp, and completion status. A `backup_history` record is written after a successful export.

JSON and ZIP imports perform structure/table/metadata validation and show a count preview before any restoration. The UI deliberately does not silently overwrite production data. A full merge or restoration should be executed through a separately authorized server-side import operation with dependency ordering, duplicate/conflict review, explicit confirmation, totals/sequence validation, RLS tests, and attachment/authentication restoration handled separately.

## GitHub Pages deployment

`.github/workflows/pages.yml` builds the Vite app for the `/Calculator/` project-site path and deploys `dist/` to GitHub Pages. Define `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` as repository Actions variables. These are frontend configuration values; never use a service-role key.

## Tests and verification

- `pnpm test` runs integer-paise calculation tests plus financial-year boundary, category-number formatting, and hide/exclude/cancellation semantics.
- `pnpm build` type-checks and bundles the frontend.
- Live verification should confirm migration history, view security-invoker configuration, allocator privileges, RLS behavior for each role, preserved record counts, FY-transition numbering, concurrent allocation, cancellation stock reversal, and backup/import validation.

## Known limitations

Supplier purchase UI, supplier payment settlement, full double-entry financial statements, PDF rendering from the legacy template, and a server-side merge/full-restoration import RPC remain separate follow-on work. The current import UI is intentionally a validated preview rather than a destructive production restore. Existing Supabase linter warnings unrelated to the new objects should be reviewed in the project dashboard before a production compliance sign-off.
