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
