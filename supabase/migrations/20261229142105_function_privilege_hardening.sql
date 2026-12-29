-- Supabase may grant EXECUTE directly to anon through default privileges even after PUBLIC is revoked.
-- Business functions must only be callable by an authenticated user and still enforce owner RLS checks.
REVOKE ALL PRIVILEGES ON FUNCTION public.is_workspace_admin() FROM anon, PUBLIC;
REVOKE ALL PRIVILEGES ON FUNCTION public.finalize_sale(jsonb, uuid) FROM anon, PUBLIC;
REVOKE ALL PRIVILEGES ON FUNCTION public.adjust_inventory(uuid, integer, text, text, bigint) FROM anon, PUBLIC;
REVOKE ALL PRIVILEGES ON FUNCTION public.receive_purchase_line(uuid, integer) FROM anon, PUBLIC;

GRANT EXECUTE ON FUNCTION public.is_workspace_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_sale(jsonb, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.adjust_inventory(uuid, integer, text, text, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.receive_purchase_line(uuid, integer) TO authenticated;
