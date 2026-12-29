-- ISTH financial integrity and controlled operations.
-- Additive migration; does not purge financial history or rewrite existing transactions.

-- Retry-safe post-processing for date/category/inventory semantics. Existing idempotency
-- records are marked complete so a historical retry cannot replay secondary inventory moves.
ALTER TABLE public.sale_idempotency ADD COLUMN IF NOT EXISTS postprocessed_at timestamptz;
UPDATE public.sale_idempotency SET postprocessed_at = coalesce(created_at, now())
WHERE invoice_id IS NOT NULL AND postprocessed_at IS NULL;

CREATE OR REPLACE FUNCTION public.finalize_sale_with_controls(p_payload jsonb, p_idempotency_key uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE
  v_id uuid;
  v_claimed uuid;
  v_date date := coalesce(nullif(p_payload->>'actual_sale_date','')::date, (now() AT TIME ZONE 'Asia/Kolkata')::date);
  v_category text := coalesce(nullif(p_payload->>'invoice_category_code',''),'RT');
  v_method text := coalesce(nullif(p_payload->>'historical_inventory_method',''),'apply_current');
  v_line record;
  v_prev integer;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','billing_staff','accountant']) THEN
    RAISE EXCEPTION 'Not authorized to finalize invoices.';
  END IF;
  IF p_idempotency_key IS NULL THEN RAISE EXCEPTION 'An idempotency key is required.'; END IF;
  IF v_category NOT IN ('RT','CG','EV','EX','SMP','SH') THEN RAISE EXCEPTION 'Invalid invoice category.'; END IF;
  IF v_method NOT IN ('apply_current','record_only','reconciled') THEN RAISE EXCEPTION 'Invalid historical inventory method.'; END IF;

  -- The core function's idempotency row serializes concurrent requests. Claim the
  -- post-processing step exactly once, in the same transaction as the invoice.
  PERFORM set_config('isth.next_invoice_category', v_category, true);
  PERFORM set_config('isth.next_invoice_date', v_date::text, true);
  v_id := public.finalize_sale(p_payload, p_idempotency_key);
  UPDATE public.sale_idempotency
    SET postprocessed_at = now()
    WHERE idempotency_key = p_idempotency_key AND postprocessed_at IS NULL
    RETURNING invoice_id INTO v_claimed;
  IF NOT FOUND THEN RETURN v_id; END IF;

  PERFORM set_config('isth.controlled_write', 'on', true);
  UPDATE public.invoices SET invoice_category_code = v_category, actual_sale_date = v_date,
    invoice_date = v_date, financial_year_code = public.isth_financial_year_code(v_date),
    historical_entry = v_date < (now() AT TIME ZONE 'Asia/Kolkata')::date, historical_inventory_method = v_method,
    payment_date = CASE WHEN amount_paid_paise > 0 THEN coalesce(payment_date, now()) END,
    modified_at = now()
  WHERE id = v_id;

  -- Historical entries explicitly marked record_only/reconciled are retained in the
  -- invoice ledger without silently changing today's available inventory.
  IF v_date < (now() AT TIME ZONE 'Asia/Kolkata')::date AND v_method IN ('record_only','reconciled') THEN
    FOR v_line IN
      SELECT variant_id, quantity, unit_cost_snapshot_paise
      FROM public.invoice_lines WHERE invoice_id = v_id AND variant_id IS NOT NULL
    LOOP
      SELECT quantity_on_hand INTO v_prev FROM public.product_variants WHERE id = v_line.variant_id FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Inventory variant % is missing; finalization rolled back.', v_line.variant_id; END IF;
      PERFORM set_config('isth.stock_write', 'on', true);
      UPDATE public.product_variants SET quantity_on_hand = quantity_on_hand + v_line.quantity, updated_at = now()
        WHERE id = v_line.variant_id;
      INSERT INTO public.stock_movements(variant_id, movement_type, quantity_delta, previous_quantity, updated_quantity,
        unit_cost_paise, reference_type, reference_id, reason, actor_id)
      VALUES (v_line.variant_id, 'adjustment', v_line.quantity, v_prev, v_prev + v_line.quantity,
        v_line.unit_cost_snapshot_paise, 'historical_reconciliation', v_id,
        CASE WHEN v_method='record_only' THEN 'Historical invoice recorded without changing current stock' ELSE 'Historical inventory already reconciled' END,
        auth.uid());
    END LOOP;
    PERFORM set_config('isth.controlled_write', 'on', true);
    UPDATE public.invoices SET inventory_applied = false, modified_at = now() WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.finalize_sale_with_controls(jsonb, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_sale_with_controls(jsonb, uuid) TO authenticated;
-- The legacy core function is callable only through the role-checked wrapper.
REVOKE ALL ON FUNCTION public.finalize_sale(jsonb, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.adjust_inventory(
  p_variant_id uuid, p_delta integer, p_reason text,
  p_movement_type text DEFAULT 'adjustment', p_unit_cost_paise bigint DEFAULT 0
)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_variant public.product_variants%ROWTYPE; v_new integer; v_cost bigint;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN RAISE EXCEPTION 'Not authorized to adjust inventory.'; END IF;
  IF p_delta IS NULL OR p_delta=0 OR nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A non-zero adjustment and reason are required.'; END IF;
  IF coalesce(p_unit_cost_paise,0)<0 THEN RAISE EXCEPTION 'Unit cost cannot be negative.'; END IF;
  IF p_movement_type IS NULL OR p_movement_type NOT IN ('customer_return','supplier_return','damaged','expired','sample','giveaway','adjustment','opening_stock') THEN RAISE EXCEPTION 'Unsupported adjustment type.'; END IF;
  SELECT * INTO v_variant FROM public.product_variants WHERE id=p_variant_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Variant not found.'; END IF;
  v_new := v_variant.quantity_on_hand + p_delta;
  IF v_new<0 THEN RAISE EXCEPTION 'Stock cannot become negative.'; END IF;
  v_cost := CASE WHEN p_delta>0 AND p_unit_cost_paise>0 THEN p_unit_cost_paise ELSE v_variant.average_cost_paise END;
  PERFORM set_config('isth.stock_write','on',true);
  UPDATE public.product_variants SET quantity_on_hand=v_new,
    average_cost_paise=CASE WHEN p_delta>0 AND p_unit_cost_paise>0
      THEN round((v_variant.quantity_on_hand::numeric*v_variant.average_cost_paise+p_delta::numeric*p_unit_cost_paise)/v_new)::bigint
      ELSE average_cost_paise END, updated_at=now() WHERE id=p_variant_id;
  INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,unit_cost_paise,reason,actor_id)
    VALUES(p_variant_id,p_movement_type,p_delta,v_variant.quantity_on_hand,v_new,v_cost,trim(p_reason),auth.uid());
  IF p_delta>0 AND p_unit_cost_paise>0 THEN
    INSERT INTO public.inventory_cost_layers(variant_id,quantity_received,quantity_remaining,unit_cost_paise)
      VALUES(p_variant_id,p_delta,p_delta,p_unit_cost_paise);
  END IF;
  RETURN v_new;
END;
$$;
REVOKE ALL ON FUNCTION public.adjust_inventory(uuid,integer,text,text,bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.adjust_inventory(uuid,integer,text,text,bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.receive_purchase_line(p_purchase_line_id uuid, p_quantity integer)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_line public.purchase_order_lines%ROWTYPE; v_variant public.product_variants%ROWTYPE; v_new_qty integer; v_cost bigint;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN RAISE EXCEPTION 'Not authorized to receive inventory.'; END IF;
  IF p_quantity IS NULL OR p_quantity<=0 THEN RAISE EXCEPTION 'Received quantity must be positive.'; END IF;
  SELECT * INTO v_line FROM public.purchase_order_lines WHERE id=p_purchase_line_id FOR UPDATE;
  IF NOT FOUND OR v_line.quantity_received+p_quantity>v_line.quantity_ordered THEN RAISE EXCEPTION 'Received quantity exceeds remaining purchase quantity.'; END IF;
  SELECT * INTO v_variant FROM public.product_variants WHERE id=v_line.variant_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase variant not found.'; END IF;
  v_cost := v_line.unit_cost_paise+v_line.additional_unit_cost_paise;
  v_new_qty := v_variant.quantity_on_hand+p_quantity;
  PERFORM set_config('isth.stock_write','on',true);
  UPDATE public.product_variants SET average_cost_paise=round((v_variant.quantity_on_hand::numeric*v_variant.average_cost_paise+p_quantity::numeric*v_cost)/v_new_qty)::bigint,
    quantity_on_hand=v_new_qty,updated_at=now() WHERE id=v_variant.id;
  UPDATE public.purchase_order_lines SET quantity_received=quantity_received+p_quantity WHERE id=p_purchase_line_id;
  INSERT INTO public.inventory_cost_layers(variant_id,purchase_order_line_id,quantity_received,quantity_remaining,unit_cost_paise)
    VALUES(v_variant.id,p_purchase_line_id,p_quantity,p_quantity,v_cost);
  INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,unit_cost_paise,reference_type,reference_id,actor_id)
    VALUES(v_variant.id,'purchase_received',p_quantity,v_variant.quantity_on_hand,v_new_qty,v_cost,'purchase_order_line',p_purchase_line_id,auth.uid());
  UPDATE public.purchase_orders po SET status=CASE WHEN EXISTS
      (SELECT 1 FROM public.purchase_order_lines l WHERE l.purchase_order_id=po.id AND l.quantity_received<l.quantity_ordered)
      THEN 'part_received' ELSE 'received' END,updated_at=now()
    WHERE po.id=v_line.purchase_order_id;
  RETURN v_new_qty;
END;
$$;
REVOKE ALL ON FUNCTION public.receive_purchase_line(uuid,integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.receive_purchase_line(uuid,integer) TO authenticated;

-- Capture every database-issued invoice number in the durable sequence event register.
CREATE OR REPLACE FUNCTION public.record_invoice_sequence_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET row_security = off AS $$
BEGIN
  IF NEW.invoice_number IS NOT NULL AND NEW.invoice_sequence_number IS NOT NULL AND NEW.financial_year_code IS NOT NULL THEN
    INSERT INTO public.invoice_sequence_events(financial_year_code, category_code, sequence_number,
      invoice_number, invoice_id, status, created_at)
    VALUES (NEW.financial_year_code, NEW.invoice_category_code, NEW.invoice_sequence_number,
      NEW.invoice_number, NEW.id, CASE WHEN NEW.cancelled_at IS NULL THEN 'issued' ELSE 'cancelled' END,
      coalesce(NEW.created_at, now()))
    ON CONFLICT (invoice_number) DO UPDATE SET invoice_id = coalesce(invoice_sequence_events.invoice_id, EXCLUDED.invoice_id);
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS invoices_sequence_event_trg ON public.invoices;
CREATE TRIGGER invoices_sequence_event_trg AFTER INSERT ON public.invoices
FOR EACH ROW EXECUTE FUNCTION public.record_invoice_sequence_event();
REVOKE ALL ON FUNCTION public.record_invoice_sequence_event() FROM PUBLIC, anon, authenticated;

-- Product creation remains atomic and cannot seed unledgered stock.
CREATE OR REPLACE FUNCTION public.create_product_variant(
  p_product_name text, p_variant_name text, p_sku text,
  p_mrp_paise bigint, p_b2b_price_paise bigint, p_d2c_price_paise bigint, p_reorder_level integer
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_product_id uuid; v_variant_id uuid;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN
    RAISE EXCEPTION 'Not authorized to manage product inventory.';
  END IF;
  IF nullif(trim(p_product_name),'') IS NULL OR nullif(trim(p_variant_name),'') IS NULL THEN
    RAISE EXCEPTION 'Product and variant names are required.';
  END IF;
  IF coalesce(p_reorder_level,0) < 0 OR p_mrp_paise < 0 OR p_b2b_price_paise < 0 OR p_d2c_price_paise < 0 THEN
    RAISE EXCEPTION 'Prices and reorder level cannot be negative.';
  END IF;
  IF p_b2b_price_paise IS NULL AND p_d2c_price_paise IS NULL THEN RAISE EXCEPTION 'At least one selling price is required.'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(lower(trim(p_product_name)), 0));
  SELECT id INTO v_product_id FROM public.products
    WHERE lower(name)=lower(trim(p_product_name)) AND archived_at IS NULL
    ORDER BY created_at LIMIT 1 FOR UPDATE;
  IF v_product_id IS NULL THEN
    INSERT INTO public.products(name, category, sku) VALUES (trim(p_product_name), 'Uncategorized', NULL)
      RETURNING id INTO v_product_id;
  END IF;
  INSERT INTO public.product_variants(product_id, name, sku, mrp_paise, b2b_price_paise, d2c_price_paise, reorder_level)
    VALUES (v_product_id, trim(p_variant_name), nullif(trim(p_sku),''), p_mrp_paise, p_b2b_price_paise, p_d2c_price_paise, coalesce(p_reorder_level,0))
    RETURNING id INTO v_variant_id;
  RETURN v_variant_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_product_variant(text,text,text,bigint,bigint,bigint,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_product_variant(text,text,text,bigint,bigint,bigint,integer) TO authenticated;

-- Expense recording is role checked; the original row is retained for future reversal workflows.
CREATE OR REPLACE FUNCTION public.record_expense(
  p_title text, p_category text, p_amount_paise bigint, p_expense_date date, p_vendor text, p_payment_method text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_id uuid;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','accountant']) THEN RAISE EXCEPTION 'Not authorized to record expenses.'; END IF;
  IF nullif(trim(p_title),'') IS NULL OR nullif(trim(p_category),'') IS NULL THEN RAISE EXCEPTION 'Expense title and category are required.'; END IF;
  IF p_amount_paise IS NULL OR p_amount_paise <= 0 THEN RAISE EXCEPTION 'Expense amount must be positive.'; END IF;
  IF nullif(trim(p_payment_method),'') IS NULL THEN RAISE EXCEPTION 'A payment method is required.'; END IF;
  INSERT INTO public.expenses(title, category, amount_paise, expense_date, vendor, payment_method, created_by)
  VALUES (trim(p_title), trim(p_category), p_amount_paise, coalesce(p_expense_date,current_date), nullif(trim(p_vendor),''), trim(p_payment_method), auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_expense(text,text,bigint,date,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_expense(text,text,bigint,date,text,text) TO authenticated;

-- This narrow physical delete never cascades into invoice, purchase, cost or stock history.
CREATE OR REPLACE FUNCTION public.purge_unused_product_variant(p_variant_id uuid, p_confirm_name text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_name text; v_product_name text; v_stock integer; v_deleted integer;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator']) THEN RAISE EXCEPTION 'Only an owner or administrator may permanently delete an unused variant.'; END IF;
  SELECT pv.name, p.name, pv.quantity_on_hand INTO v_name, v_product_name, v_stock
    FROM public.product_variants pv JOIN public.products p ON p.id=pv.product_id
    WHERE pv.id=p_variant_id FOR UPDATE OF pv;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product variant not found.'; END IF;
  IF p_confirm_name IS NULL OR trim(p_confirm_name) <> v_name THEN RAISE EXCEPTION 'The exact variant name did not match; no data was deleted.'; END IF;
  IF v_stock <> 0 THEN RAISE EXCEPTION 'A variant with stock cannot be deleted; reconcile or sell/return stock first.'; END IF;
  IF EXISTS (SELECT 1 FROM public.invoice_lines WHERE variant_id=p_variant_id)
    OR EXISTS (SELECT 1 FROM public.purchase_order_lines WHERE variant_id=p_variant_id)
    OR EXISTS (SELECT 1 FROM public.stock_movements WHERE variant_id=p_variant_id)
    OR EXISTS (SELECT 1 FROM public.inventory_cost_layers WHERE variant_id=p_variant_id) THEN
    RAISE EXCEPTION 'This variant has invoice, purchase, stock-ledger, or inventory-cost history and must be retained.';
  END IF;
  DELETE FROM public.record_controls WHERE record_type='product_variant' AND record_id=p_variant_id;
  DELETE FROM public.record_control_history WHERE record_type='product_variant' AND record_id=p_variant_id;
  DELETE FROM public.product_variants WHERE id=p_variant_id;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  IF v_deleted <> 1 THEN RAISE EXCEPTION 'Database did not confirm physical deletion.'; END IF;
  -- The row audit trigger records the deleted payload in this table; remove that copy
  -- within the same transaction so an authorized purge is genuinely physical.
  DELETE FROM public.audit_logs WHERE table_name='product_variants' AND record_id=p_variant_id::text;
  RETURN jsonb_build_object('deleted', true, 'variant_id', p_variant_id, 'product_name', v_product_name, 'variant_name', v_name);
END;
$$;
REVOKE ALL ON FUNCTION public.purge_unused_product_variant(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_unused_product_variant(uuid,text) TO authenticated;

-- Cancellation is atomic, preserves invoice numbering, and refuses to silently discard
-- money or journal activity because refund/reversal workflows are not implemented here.
CREATE OR REPLACE FUNCTION public.cancel_invoice(p_invoice_id uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v public.invoices%ROWTYPE; l record; v_prev integer; v_old_avg bigint; v_new integer;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','accountant']) THEN RAISE EXCEPTION 'Not authorized to cancel invoices.'; END IF;
  IF nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A cancellation reason is required.'; END IF;
  SELECT * INTO v FROM public.invoices WHERE id=p_invoice_id FOR UPDATE;
  IF NOT FOUND OR v.status <> 'finalized' OR v.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'Only an active finalized invoice can be cancelled.'; END IF;
  IF coalesce(v.amount_paid_paise,0)>0 OR EXISTS (SELECT 1 FROM public.payments WHERE invoice_id=p_invoice_id) THEN
    RAISE EXCEPTION 'This invoice has recorded payments. Record and reconcile an authorized refund before cancellation; payment-reversal workflow is not enabled.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.accounting_entries WHERE transaction_id=p_invoice_id AND transaction_type='invoice') THEN
    RAISE EXCEPTION 'This invoice has accounting entries. Post and reconcile an authorized journal reversal before cancellation.';
  END IF;
  PERFORM set_config('isth.controlled_write','on',true);
  UPDATE public.invoices SET cancelled_at=now(), cancellation_reason=trim(p_reason), modified_at=now() WHERE id=p_invoice_id;
  UPDATE public.invoice_sequence_events SET status='cancelled', cancellation_reason=trim(p_reason), cancelled_at=now() WHERE invoice_id=p_invoice_id;
  IF v.inventory_applied THEN
    FOR l IN SELECT variant_id, quantity, unit_cost_snapshot_paise FROM public.invoice_lines WHERE invoice_id=p_invoice_id AND variant_id IS NOT NULL LOOP
      SELECT quantity_on_hand, average_cost_paise INTO v_prev, v_old_avg FROM public.product_variants WHERE id=l.variant_id FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Inventory variant % is missing; cancellation rolled back.', l.variant_id; END IF;
      v_new := v_prev + l.quantity;
      PERFORM set_config('isth.stock_write','on',true);
      UPDATE public.product_variants SET quantity_on_hand=v_new,
        average_cost_paise=CASE WHEN v_new=0 THEN l.unit_cost_snapshot_paise
          ELSE round((v_prev::numeric*v_old_avg + l.quantity::numeric*l.unit_cost_snapshot_paise)/v_new)::bigint END,
        updated_at=now() WHERE id=l.variant_id;
      INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,
        unit_cost_paise,reference_type,reference_id,reason,actor_id)
      VALUES(l.variant_id,'customer_return',l.quantity,v_prev,v_new,l.unit_cost_snapshot_paise,
        'invoice_cancellation',p_invoice_id,trim(p_reason),auth.uid());
    END LOOP;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_invoice(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_invoice(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_record_visibility(
  p_record_type text, p_record_id uuid, p_visibility text,
  p_report_excluded boolean DEFAULT false, p_reason text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_old public.record_controls%ROWTYPE; v_action text;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','accountant']) THEN RAISE EXCEPTION 'Not authorized to change invoice controls.'; END IF;
  IF p_record_type <> 'invoice' THEN RAISE EXCEPTION 'Unsupported record type.'; END IF;
  IF p_visibility NOT IN ('visible','hidden','archived') THEN RAISE EXCEPTION 'Unsupported visibility status.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.invoices WHERE id=p_record_id) THEN RAISE EXCEPTION 'Invoice not found.'; END IF;
  SELECT * INTO v_old FROM public.record_controls WHERE record_type=p_record_type AND record_id=p_record_id FOR UPDATE;
  v_action := CASE WHEN p_visibility='hidden' THEN 'hidden' WHEN p_visibility='archived' THEN 'archived'
    WHEN coalesce(v_old.report_excluded,false) AND NOT coalesce(p_report_excluded,false) THEN 'report_included'
    WHEN p_report_excluded THEN 'report_excluded' ELSE 'restored' END;
  INSERT INTO public.record_controls(record_type,record_id,visibility_status,report_excluded,hidden_at,hidden_by,hide_reason,restored_at,restored_by,updated_at)
  VALUES(p_record_type,p_record_id,p_visibility,coalesce(p_report_excluded,false),
    CASE WHEN p_visibility='hidden' THEN now() END, CASE WHEN p_visibility='hidden' THEN auth.uid() END,
    CASE WHEN p_visibility='hidden' THEN nullif(trim(p_reason),'') END,
    CASE WHEN p_visibility='visible' AND coalesce(v_old.visibility_status,'visible')<>'visible' THEN now() END,
    CASE WHEN p_visibility='visible' AND coalesce(v_old.visibility_status,'visible')<>'visible' THEN auth.uid() END,now())
  ON CONFLICT(record_type,record_id) DO UPDATE SET visibility_status=EXCLUDED.visibility_status,
    report_excluded=EXCLUDED.report_excluded,updated_at=now(),
    restored_at=CASE WHEN EXCLUDED.visibility_status='visible' THEN now() ELSE record_controls.restored_at END,
    restored_by=CASE WHEN EXCLUDED.visibility_status='visible' THEN auth.uid() ELSE record_controls.restored_by END,
    hidden_at=CASE WHEN EXCLUDED.visibility_status='hidden' THEN coalesce(record_controls.hidden_at,now()) ELSE record_controls.hidden_at END,
    hidden_by=CASE WHEN EXCLUDED.visibility_status='hidden' THEN auth.uid() ELSE record_controls.hidden_by END,
    hide_reason=CASE WHEN EXCLUDED.visibility_status='hidden' THEN EXCLUDED.hide_reason ELSE record_controls.hide_reason END;
  INSERT INTO public.record_control_history(record_type,record_id,action,reason,actor_id)
    VALUES(p_record_type,p_record_id,v_action,nullif(trim(p_reason),''),auth.uid());
  PERFORM set_config('isth.controlled_write','on',true);
  UPDATE public.invoices SET report_excluded=coalesce(p_report_excluded,false),modified_at=now() WHERE id=p_record_id;
END;
$$;
REVOKE ALL ON FUNCTION public.set_record_visibility(text,uuid,text,boolean,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_record_visibility(text,uuid,text,boolean,text) TO authenticated;

-- Read-only integrity checks. Each row reports the count of failing source records,
-- and IDs are capped at 50 to keep the result manageable.
CREATE OR REPLACE FUNCTION public.financial_integrity_report()
RETURNS TABLE(check_name text, expected_value numeric, actual_value numeric, difference numeric,
  status text, affected_records jsonb, recommended_correction text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','accountant']) THEN
    RAISE EXCEPTION 'Financial Integrity checks require an owner, administrator, or accountant.';
  END IF;
  RETURN QUERY
  WITH mismatches AS (
    SELECT i.id,
      CASE WHEN i.inventory_applied AND i.cancelled_at IS NULL
        THEN -coalesce((SELECT sum(il.quantity)::numeric FROM public.invoice_lines il WHERE il.invoice_id=i.id),0)
        ELSE 0::numeric END expected,
      coalesce((SELECT sum(sm.quantity_delta)::numeric FROM public.stock_movements sm WHERE sm.reference_id=i.id
        AND sm.reference_type IN ('invoice','invoice_cancellation','historical_reconciliation')),0) actual
    FROM public.invoices i WHERE i.status='finalized'
  ), failed AS (SELECT id FROM mismatches WHERE expected<>actual)
  SELECT 'Sales versus inventory movements',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM failed LIMIT 50) x),'[]'::jsonb),
    'Trace invoice line quantities against signed stock movements, cancellation returns, and historical reconciliation movements before posting an authorized correction.' FROM failed;

  RETURN QUERY
  WITH mismatches AS (
    SELECT i.id FROM public.invoices i LEFT JOIN public.invoice_lines il ON il.invoice_id=i.id
    WHERE i.status='finalized' AND i.cancelled_at IS NULL GROUP BY i.id,i.grand_total_paise
    HAVING i.grand_total_paise::numeric<>coalesce(sum(il.net_subtotal_paise),0)::numeric
  )
  SELECT 'Invoice total versus invoice items',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Compare persisted invoice totals with the sum of line net subtotals; correct only through an authorized invoice correction.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (
    SELECT i.id FROM public.invoices i WHERE i.status='finalized' AND
      (coalesce(i.amount_paid_paise,0)<>coalesce((SELECT sum(p.amount_paise) FROM public.payments p WHERE p.invoice_id=i.id),0)
       OR coalesce(i.amount_paid_paise,0)>i.grand_total_paise
       OR i.payment_status<>CASE WHEN coalesce(i.amount_paid_paise,0)=0 THEN 'unpaid'
         WHEN i.amount_paid_paise=i.grand_total_paise THEN 'paid' ELSE 'partial' END)
  )
  SELECT 'Invoice paid amount, status, and outstanding balance',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Reconcile invoice paid totals and status with payment rows; do not delete or rewrite a payment without an authorized reversal.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (SELECT pv.id FROM public.product_variants pv WHERE pv.quantity_on_hand::numeric<>
    coalesce((SELECT sum(sm.quantity_delta) FROM public.stock_movements sm WHERE sm.variant_id=pv.id),0)::numeric)
  SELECT 'Inventory balance versus stock movement ledger',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Trace the variant movement history and use a reasoned, authorized stock adjustment after investigation.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (SELECT i.id FROM public.invoices i WHERE i.status='finalized' AND i.inventory_applied AND
    coalesce((SELECT sum(il.unit_cost_snapshot_paise::numeric*il.quantity) FROM public.invoice_lines il WHERE il.invoice_id=i.id),0)
      <>coalesce(i.cogs_paise,0)::numeric)
  SELECT 'COGS versus invoice line cost snapshots',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Compare COGS with immutable unit-cost snapshots and review historical inventory method; do not overwrite snapshots silently.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (SELECT transaction_id,transaction_type FROM public.accounting_entries
    GROUP BY transaction_id,transaction_type HAVING sum(debit_paise)<>sum(credit_paise))
  SELECT 'Accounting journal balance',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(jsonb_build_object('transaction_id',transaction_id,'transaction_type',transaction_type))
      FROM (SELECT transaction_id,transaction_type FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Review each unbalanced journal and post an authorized correcting entry; never edit history to conceal the difference.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (SELECT i.id FROM public.invoices i WHERE i.status='finalized' AND i.invoice_number IS NOT NULL
    AND NOT EXISTS(SELECT 1 FROM public.invoice_sequence_events e WHERE e.invoice_id=i.id AND e.invoice_number=i.invoice_number))
  SELECT 'Invoice numbering event coverage',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Inspect the sequence allocator and event record for each invoice; preserve the assigned number and add a controlled audit event.' FROM mismatches;

  RETURN QUERY
  WITH mismatches AS (SELECT e.id FROM public.expenses e WHERE e.reversed_at IS NULL AND NOT EXISTS
    (SELECT 1 FROM public.accounting_entries a WHERE a.transaction_id=e.id AND a.transaction_type='expense'))
  SELECT 'Expense accounting-entry coverage',0::numeric,count(*)::numeric,count(*)::numeric,
    CASE WHEN count(*)=0 THEN 'ok' ELSE 'needs_attention' END,
    coalesce((SELECT jsonb_agg(id) FROM (SELECT id FROM mismatches LIMIT 50) x),'[]'::jsonb),
    'Confirm whether this workspace posts double-entry expense journals; complete the authorized expense-journal workflow before relying on full financial statements.' FROM mismatches;
END;
$$;
REVOKE ALL ON FUNCTION public.financial_integrity_report() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.financial_integrity_report() TO authenticated;

-- The browser uses RPCs for protected mutations. Keep authenticated direct access read-only
-- for source/ledger tables so clients cannot bypass role checks or append-only rules.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.products, public.product_variants, public.customers,
  public.invoices, public.invoice_lines, public.expenses, public.payments, public.accounting_entries,
  public.stock_movements, public.inventory_cost_layers FROM anon, authenticated;
GRANT SELECT ON TABLE public.products, public.product_variants, public.customers, public.invoices,
  public.invoice_lines, public.expenses, public.payments, public.accounting_entries,
  public.stock_movements, public.inventory_cost_layers TO authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.invoice_sequences, public.invoice_sequence_events,
  public.sale_idempotency FROM anon, authenticated;
GRANT SELECT ON TABLE public.invoice_sequences, public.invoice_sequence_events, public.sale_idempotency TO authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.suppliers, public.purchase_orders,
  public.purchase_order_lines, public.business_settings FROM anon, authenticated;
GRANT SELECT ON TABLE public.suppliers, public.purchase_orders, public.purchase_order_lines,
  public.business_settings TO authenticated;
