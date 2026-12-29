-- Explicitly undo Supabase's broad default grants before granting only application-required access.
-- RLS remains enabled; this limits both anonymous access and direct mutation of append-only ledgers.

REVOKE ALL PRIVILEGES ON TABLE
  public.owner_access, public.admin_profiles, public.products, public.business_settings,
  public.invoices, public.invoice_lines, public.customers, public.product_variants,
  public.suppliers, public.purchase_orders, public.purchase_order_lines,
  public.inventory_cost_layers, public.stock_movements, public.expenses,
  public.payments, public.accounting_entries, public.audit_logs, public.sale_idempotency
FROM anon, authenticated;

GRANT SELECT ON TABLE public.owner_access, public.admin_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE
  public.products, public.business_settings, public.invoices, public.invoice_lines,
  public.customers, public.product_variants, public.suppliers,
  public.purchase_orders, public.purchase_order_lines, public.expenses
TO authenticated;
GRANT SELECT ON TABLE
  public.inventory_cost_layers, public.stock_movements, public.payments,
  public.accounting_entries, public.audit_logs, public.sale_idempotency
TO authenticated;

REVOKE ALL PRIVILEGES ON SEQUENCE public.audit_logs_id_seq FROM anon, authenticated;

-- The app never deletes business records directly; archive or reversal workflows preserve history.
REVOKE DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE
  public.products, public.business_settings, public.invoices, public.invoice_lines,
  public.customers, public.product_variants, public.suppliers, public.purchase_orders,
  public.purchase_order_lines, public.inventory_cost_layers, public.stock_movements,
  public.expenses, public.payments, public.accounting_entries, public.audit_logs,
  public.sale_idempotency, public.owner_access, public.admin_profiles
FROM authenticated;

COMMENT ON TABLE public.stock_movements IS 'Append-only stock ledger. Authenticated clients may read; stock RPCs write as the definer.';
COMMENT ON TABLE public.payments IS 'Append-only invoice payments. Authenticated clients may read; transaction RPCs write as the definer.';
COMMENT ON TABLE public.audit_logs IS 'Append-only activity audit. Authenticated clients may read; audit triggers write as the definer.';
