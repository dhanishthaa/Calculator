-- ISTH security follow-up
-- Keeps the enterprise migration additive while tightening newly introduced objects.

ALTER FUNCTION public.isth_financial_year_code(date) SET search_path = pg_catalog;

REVOKE ALL ON FUNCTION public.allocate_invoice_number(text, date) FROM PUBLIC, anon, authenticated;

DROP VIEW IF EXISTS public.invoice_register;
CREATE VIEW public.invoice_register
WITH (security_invoker = true)
AS
SELECT
  i.id,
  i.invoice_number,
  i.invoice_category_code,
  i.financial_year_code,
  i.invoice_sequence_number,
  i.customer_name,
  i.customer_phone,
  i.customer_email,
  i.customer_type,
  i.grand_total_paise,
  i.amount_paid_paise,
  i.payment_status,
  i.payment_method,
  i.invoice_date,
  i.actual_sale_date,
  i.payment_date,
  i.created_at,
  i.modified_at,
  i.status,
  i.cancelled_at,
  i.cancellation_reason,
  i.historical_entry,
  i.historical_inventory_method,
  i.inventory_applied,
  i.report_excluded,
  coalesce(rc.visibility_status, 'visible') AS visibility_status,
  coalesce(rc.report_excluded, false) AS control_report_excluded
FROM public.invoices i
LEFT JOIN public.record_controls rc
  ON rc.record_type = 'invoice' AND rc.record_id = i.id;

GRANT SELECT ON public.invoice_register TO authenticated;
