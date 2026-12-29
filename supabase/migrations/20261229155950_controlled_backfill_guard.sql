-- One-time prerequisite for additive legacy metadata backfill.
-- The controlled-write flag is only honored by trusted server-side workflows.
CREATE OR REPLACE FUNCTION public.guard_finalized_invoice()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth AS $$
DECLARE v_status text;
BEGIN
  IF current_setting('isth.controlled_write', true) = 'on' THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  IF TG_TABLE_NAME = 'invoices' THEN
    IF TG_OP = 'DELETE' AND OLD.status = 'finalized' THEN RAISE EXCEPTION 'Finalized invoices cannot be deleted; use a cancellation or reversal workflow.'; END IF;
    IF TG_OP = 'UPDATE' AND OLD.status = 'finalized' THEN RAISE EXCEPTION 'Finalized invoices are immutable; use a controlled workflow.'; END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  IF TG_OP = 'INSERT' THEN SELECT status INTO v_status FROM public.invoices WHERE id = NEW.invoice_id;
  ELSE SELECT status INTO v_status FROM public.invoices WHERE id = OLD.invoice_id;
  END IF;
  IF v_status = 'finalized' THEN RAISE EXCEPTION 'Lines for a finalized invoice are immutable.'; END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;
