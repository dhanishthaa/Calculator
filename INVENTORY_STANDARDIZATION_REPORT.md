# ISTH inventory standardization report

## Delivered architecture

The inventory UI now uses one unified catalogue with four columns:

| PRODUCT | PERFUME | OIL | ACTIONS |
|---|---|---|---|
| One row per fragrance | Independent perfume sizes | Independent oil sizes | One Manage menu |

The old `PERFUME | ML | OIL` tabs were removed. `ML` is now a numeric size attribute. The only variant types are `P` for Perfume and `O` for Perfume Oil.

The main table supports unified search across product name, Product ID, fragrance code, SKU, and size. Filters cover active products, hidden products, perfume variants, oil variants, low stock, out-of-stock, and missing prices. Sorting covers product name, Product ID, original MRP, and stock quantity.

## Product ID and fragrance-code mapping

The supplied 36-product catalogue uses stable three-digit Product IDs and two-character fragrance codes.

| Product | ID | Code |
|---|---:|---|
| Kawaii Marshmallow | 111 | KM |
| First Love | 112 | FL |
| Cashmere Oud | 113 | CO |
| Orion | 114 | OR |
| The Ocean's | 115 | TO |
| Velvet Night | 116 | VN |
| Imperial | 117 | IM |
| Northern Star | 118 | NS |
| Fiery Soul | 119 | FS |
| Sweet Seduction | 120 | SS |
| Vampire Blood | 121 | VB |
| Hawas For Him | 122 | HH |
| Hawas Ice | 123 | HI |
| Ultra Male | 124 | UM |
| Musk Berry | 125 | MB |
| Le Male Elixir | 126 | LE |
| Opium Green | 127 | OG |
| Club Intense | 128 | CI |
| Yara Lattafa | 129 | YL |
| Rose Oud | 130 | RO |
| Narciso For Her | 131 | NF |
| Gucci Flora | 132 | GF |
| PDM Delina | 133 | PD |
| Burberry Weekend | 134 | BW |
| Armani Code | 135 | AC |
| Stronger Amber | 136 | SA |
| Kenzo Flower | 137 | KF |
| Red Tobacco | 138 | RT |
| Gold Intense Oud | 139 | GI |
| Wicked Secret | 140 | WS |
| CK One | 141 | CK |
| Fahrenheit | 142 | FH |
| Reef Crystal | 143 | RC |
| Ruh Khus | 144 | RK |
| Bakhoor | 145 | BK |
| Hawaii Musk | 146 | HM |

A standardized perfume SKU has the form `ISTH-XX-NNN-P<size>`. An oil SKU uses `O` instead of `P`, such as `ISTH-KM-111-P30` or `ISTH-KM-111-O10`.

## Historical data handling

The migration is additive. It keeps existing product and variant UUIDs, quantities, stock movements, invoice references, prices, and dependent records.

Before normalization, every existing variant is recorded in `inventory_sku_migration_audit`. The snapshot includes the original product UUID, variant UUID, product name, old SKU, old category, old size, and exact quantity. The same row is then updated with the resulting Product ID, fragrance code, variant type, size, and new SKU.

The ten OLD collection products are normalized to 30ml perfume variants. Sweet Seduction remains unpriced. Existing valid quantities are not updated by the migration. Ambiguous variants without a confident size or code remain marked for manual review.

## Protected operations

The new `save_unified_catalogue_variant` Supabase function handles product and variant saves. It generates Product IDs and SKUs on the backend, validates fragrance-code collisions, prevents duplicate type-and-size variants, and uses an advisory lock for concurrent writes.

Original MRP changes require owner or administrator access. Stock changes continue through the existing audited stock-movement RPC. Product visibility and permanent deletion continue through protected database functions.

The Manage menu contains:

- Edit Product
- Manage Variants
- Update Stock
- Hide Product or Restore Product
- Permanent Delete, when permitted

## Files changed

- `src/App.tsx` — unified inventory table, filters, editor, and Manage menu.
- `src/lib/repositories.ts` — unified product fields and backend save RPC.
- `src/lib/catalogue.ts` — removed ML as a category and standardized local SKU references.
- `src/lib/catalogue.test.ts` — updated 30ml and universal-SKU assertions.
- `src/styles.css` — unified catalogue and editor styling.
- `supabase/migrations/20261230120000_unified_inventory_standardization.sql` — schema normalization, audit snapshot, SKU migration, constraints, and protected RPC.

## Verification

- `pnpm build`: passed.
- `pnpm test`: passed, 20 tests across 5 files.
- `git diff --check`: passed.

The connected Supabase project is currently inactive, so the migration was not applied to the live database from this environment. Live quantity reconciliation, RLS checks, and end-to-end Supabase workflow tests must run after the project is active. The migration is designed to stop on ambiguous duplicate or conflicting data rather than silently changing it.


## Secure session and automatic logout implementation

The existing Supabase Auth system remains in use. Browser authentication state now uses `sessionStorage` rather than persistent `localStorage`: refreshes and navigation retain the current tab session, while a normal browser shutdown clears the client-held session in browsers that clear session storage on shutdown. No service-role key or raw token is exposed to the frontend.

The new migration `supabase/migrations/20261230200000_secure_session_timeout.sql` changes the backend session registry to a ten-hour inactivity window. `last_active_at` is updated only by the `touch_my_session(true)` RPC after meaningful frontend activity. The server-side `validate_my_session()` RPC lazily marks sessions expired, and `is_current_session_active()` rejects sessions older than ten hours. Existing role resolution and protected RPC/RLS access therefore deny expired sessions even if a stale page remains open.

The frontend listens for meaningful clicks, keyboard input, pointer input, form interaction, navigation-related activity, and scrolling, debounces activity updates, validates the server session every minute, and synchronizes activity across authenticated tabs with `BroadcastChannel`. On expiry it revokes the registered session, signs out locally, clears the active application state, redirects to login, and displays: `Your session has expired due to inactivity. Please log in again.`

### Session verification

- Login, refresh, and navigation behavior: implementation verified by build and existing auth lifecycle review; live Supabase execution remains pending because the connected project is inactive.
- Multiple-tab activity synchronization: implemented with `BroadcastChannel`; only the active tab's backend session is renewed.
- Ten-hour inactivity: backend-enforced through `last_active_at`, `validate_my_session()`, and `is_current_session_active()`.
- Expired protected API access: backend role/session checks return no active workspace role and protected data/RPC paths deny access.
- Browser shutdown: session storage is used instead of persistent local storage. Browser behavior around session restoration can vary when a browser's session-restore feature intentionally restores tabs; this cannot be reliably overridden by a website.
- `pnpm build`: passed.
- `pnpm test`: passed, 20 tests across 5 files.
- `git diff --check`: passed.

Live migration application, authenticated browser automation, exact ten-hour clock testing, RLS verification, and post-migration quantity reconciliation still require the Supabase project to be active.
