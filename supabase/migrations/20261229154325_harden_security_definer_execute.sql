-- Restrict exposed SECURITY DEFINER functions to the roles that actually need them.
-- Trigger functions are not application RPCs; their EXECUTE privilege is needed when
-- triggers are created, not for normal trigger invocation.

-- Trigger-only functions: neither anonymous nor authenticated clients should invoke these via RPC.
REVOKE EXECUTE ON FUNCTION public.assign_invoice_number() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_finalized_invoice() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_variant_stock_balance() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.record_business_audit() FROM PUBLIC, anon, authenticated;

-- These helpers are used by existing authenticated policy/application paths. Remove
-- implicit PUBLIC/anonymous access while preserving the authenticated role's access.
REVOKE EXECUTE ON FUNCTION public.get_my_admin_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_admin_role() TO authenticated;

REVOKE EXECUTE ON FUNCTION public.is_invoice_owner() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_invoice_owner() TO authenticated;

REVOKE EXECUTE ON FUNCTION public.is_isth_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_isth_admin() TO authenticated;
