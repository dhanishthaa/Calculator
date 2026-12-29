# RLS policy matrix

**Verified against the live Supabase project on 2026-12-29.** This matrix records RLS enablement and policy groupings; it is not a substitute for testing every effective access path.

## Live table inventory

RLS is enabled on all 18 tables below. Each table has at least one policy, and the policies observed target the `authenticated` role.

| Table | Live policy group | RLS enabled | FORCE RLS |
|---|---|---:|---:|
| `accounting_entries` | `is_workspace_admin()` for all operations; direct client grant is SELECT only | Yes | No |
| `admin_profiles` | Self or workspace-admin SELECT | Yes | No |
| `audit_logs` | Workspace-admin SELECT/INSERT policies; direct client grant is SELECT only | Yes | No |
| `business_settings` | `is_invoice_owner()` and `is_workspace_admin()` policies | Yes | No |
| `customers` | `is_workspace_admin()` for all operations | Yes | No |
| `expenses` | `is_workspace_admin()` for all operations | Yes | No |
| `inventory_cost_layers` | `is_workspace_admin()` for all operations; direct client grant is SELECT only | Yes | No |
| `invoice_lines` | `is_invoice_owner()` and `is_workspace_admin()` policies | Yes | No |
| `invoices` | `is_invoice_owner()` and `is_workspace_admin()` policies | Yes | No |
| `owner_access` | Self or workspace-admin SELECT | Yes | No |
| `payments` | `is_workspace_admin()` for all operations; direct client grant is SELECT only | Yes | No |
| `product_variants` | `is_workspace_admin()` for all operations | Yes | No |
| `products` | `is_invoice_owner()` and `is_workspace_admin()` policies | Yes | No |
| `purchase_order_lines` | `is_workspace_admin()` for all operations | Yes | No |
| `purchase_orders` | `is_workspace_admin()` for all operations | Yes | No |
| `sale_idempotency` | `is_workspace_admin()` for all operations; direct client grant is SELECT only | Yes | No |
| `stock_movements` | `is_workspace_admin()` for all operations; direct client grant is SELECT only | Yes | No |
| `suppliers` | `is_workspace_admin()` for all operations | Yes | No |

## Interpretation and caveats

- `FOR ALL` is a row-policy scope, not a table grant. The checked-in privilege migrations additionally restrict which SQL operations authenticated clients can perform.
- `is_workspace_admin()` returns true for an authenticated user with an `owner_access` row or an active `admin_profiles` row. It does not implement the finer-grained roles or business-membership checks described in the security specification.
- PostgreSQL combines permissive policies using OR. On `business_settings`, `invoice_lines`, `invoices`, and `products`, the effective read/write set is the union of the owner and workspace-admin policies; review this before adding any new permissive policy.
- RLS is not forced. Table owners and roles with `BYPASSRLS` can bypass ordinary RLS evaluation. Privileged/service credentials must never be exposed to the browser.
- This matrix lists the observed `public` schema tables only. Storage, Auth configuration, other schemas, views, and effective role grants require separate review.
