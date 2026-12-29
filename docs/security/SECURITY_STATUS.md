# Security implementation status

**Last verified:** 2026-12-29  
**Supabase project:** `jsrskcoarlkxxtfbozpg`  
**Scope:** Read-only live review plus one targeted, versioned privilege migration. This is a status snapshot, not a certification or penetration-test report.

## Applied and verified

- RLS is enabled on all 18 tables currently present in the live `public` schema. Each has at least one RLS policy. Policies target `authenticated`; business-table access is primarily gated by `is_workspace_admin()`. See [RLS_POLICY_MATRIX.md](./RLS_POLICY_MATRIX.md).
- Table grants are restricted in the existing migrations; authenticated clients have read-only access to financial/stock/audit ledgers and do not have direct `DELETE`, `TRUNCATE`, `REFERENCES`, or `TRIGGER` privileges on the listed business tables.
- The live database previously allowed `anon` to execute seven `SECURITY DEFINER` functions. Migration `20261229154325_harden_security_definer_execute` was applied and verified: anonymous execution is now false for all seven. The four trigger-only functions are also no longer executable by `authenticated`. Authenticated access remains for the three legacy helpers used by existing application/policy paths.
- The existing sale and stock RPCs remain executable by `authenticated`; their application paths include admin checks and transaction validation.
- The local production build now disables public source maps. The Pages workflow scopes `pages: write` and `id-token: write` to the deployment job and skips deployment from non-`main` refs. These repository changes are on the security review branch and take effect in the live site only after merge and deployment.

## Findings still open or not verified

- Supabase Security Advisor still reports **Leaked Password Protection Disabled**. This Auth setting is not available through the database migration interface used here; enable it in the Supabase Auth dashboard or an authorized project-settings workflow, then recheck the Advisor.
- The Advisor still reports seven `SECURITY DEFINER` functions executable by `authenticated`. The transaction RPCs and policy/legacy helpers are intentionally used by the current app or existing RLS policies; their code, ownership, search paths, and exposure should receive an individual review before changing access.
- RLS is enabled but **not forced** on these tables. Table owners and roles with `BYPASSRLS` (including Supabase service-role paths) can bypass normal RLS checks; keep privileged credentials out of the browser and verify their use separately.
- The current authorization model is a workspace-admin boolean, not the owner/admin/manager/cashier/inventory/accountant/viewer permission model in the supplied specification. There is no `business_id` membership boundary in the current schema.
- Some existing RLS policies overlap permissively (`is_invoice_owner()` and `is_workspace_admin()` policies on selected tables). PostgreSQL combines permissive policies with OR semantics; document and test each effective combination before redesign.
- `SECURITY DEFINER` functions still use non-empty `search_path` settings; only change these after reviewing and schema-qualifying each function body.
- No repository implementation was found for Storage bucket/object policies, privileged-account MFA assurance checks, backup/restore workflows, comprehensive security-event logging, or the supplied security regression suite. Provider-side Storage/Auth/backup settings were not audited here.
- Existing tests cover application calculation helpers, not anonymous/role-based database access, escalation, cross-business isolation, Storage, or RPC grant behavior.

## References

- [Supabase database linter: anonymous SECURITY DEFINER execution](https://supabase.com/docs/guides/database/database-linter?lint=0028_anon_security_definer_function_executable)
- [Supabase database linter: authenticated SECURITY DEFINER execution](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable)
- [Supabase Auth password security and leaked-password protection](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection)
- [GitHub Pages custom workflow permissions](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

## Safe deployment note

The RLS/role/Storage/MFA/backup portions of the supplied security specification are broader than a single safe production toggle. They need a staging project, test identities for each intended role, negative and positive API tests, and a reviewed migration plan before production changes. Do not treat this document or the current RLS state as proof that every acceptance criterion in the specification has passed.
