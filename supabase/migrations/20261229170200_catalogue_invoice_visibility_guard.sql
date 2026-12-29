-- Reject inactive, archived, or hidden catalogue items inside the invoice RPC itself.
CREATE OR REPLACE FUNCTION public.finalize_sale(p_payload jsonb, p_idempotency_key uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
SET row_security = off
AS $$
DECLARE
  v_invoice_id uuid;
  v_customer_id uuid;
  v_name text := nullif(trim(p_payload->>'customer_name'), '');
  v_phone text := nullif(trim(p_payload->>'customer_phone'), '');
  v_email text := nullif(trim(p_payload->>'customer_email'), '');
  v_type text := coalesce(p_payload->>'customer_type', 'D2C');
  v_payment_method text := coalesce(nullif(p_payload->>'payment_method',''), 'Unpaid');
  v_paid bigint := coalesce((p_payload->>'amount_paid_paise')::bigint, 0);
  v_order_discount bigint := coalesce((p_payload->>'order_discount_paise')::bigint, 0);
  v_subtotal bigint := 0;
  v_total_item_discounts bigint := 0;
  v_net_before_order bigint := 0;
  v_total bigint := 0;
  v_total_cogs bigint := 0;
  v_allocated bigint := 0;
  v_net_line bigint;
  v_order_alloc bigint;
  v_price bigint;
  v_cost bigint;
  v_qty integer;
  v_prev integer;
  v_unit_discount bigint;
  v_line_gross bigint;
  v_disc_type text;
  v_disc_value numeric;
  v_count integer;
  v_i integer := 0;
  v_last_eligible integer := 0;
  v_item jsonb;
  v_variant public.product_variants%ROWTYPE;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','billing_staff','accountant']) THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF p_idempotency_key IS NULL THEN RAISE EXCEPTION 'An idempotency key is required.'; END IF;
  IF v_name IS NULL OR jsonb_typeof(p_payload->'lines') <> 'array' OR jsonb_array_length(p_payload->'lines') = 0 THEN
    RAISE EXCEPTION 'Customer name and at least one invoice line are required.';
  END IF;
  IF v_type NOT IN ('B2B','D2C') THEN RAISE EXCEPTION 'Invalid customer type.'; END IF;
  IF v_paid < 0 THEN RAISE EXCEPTION 'Payment cannot be negative.'; END IF;

  INSERT INTO public.sale_idempotency(idempotency_key) VALUES (p_idempotency_key)
  ON CONFLICT (idempotency_key) DO UPDATE SET idempotency_key = EXCLUDED.idempotency_key
  RETURNING invoice_id INTO v_invoice_id;
  IF v_invoice_id IS NOT NULL THEN RETURN v_invoice_id; END IF;

  IF v_phone IS NOT NULL THEN
    INSERT INTO public.customers(name, phone, phone_normalized, email)
    VALUES (v_name, v_phone, regexp_replace(v_phone, '[^0-9]', '', 'g'), v_email)
    ON CONFLICT (phone_normalized) WHERE phone_normalized IS NOT NULL AND archived_at IS NULL
    DO UPDATE SET name = EXCLUDED.name, email = coalesce(EXCLUDED.email, customers.email), updated_at = now()
    RETURNING id INTO v_customer_id;
  ELSE
    INSERT INTO public.customers(name, email) VALUES (v_name, v_email) RETURNING id INTO v_customer_id;
  END IF;

  SELECT count(*) INTO v_count FROM jsonb_array_elements(p_payload->'lines');
  IF v_count > 10 THEN RAISE EXCEPTION 'Invoice template supports at most 10 line items.'; END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_payload->'lines') WITH ORDINALITY AS x(value, ord) ORDER BY ord LOOP
    v_i := v_i + 1;
    SELECT v.* INTO v_variant
    FROM public.product_variants v
    JOIN public.products p ON p.id = v.product_id
    WHERE v.id = (v_item->>'variant_id')::uuid
      AND v.is_active AND p.active AND p.archived_at IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.record_controls c
        WHERE c.visibility_status <> 'visible'
          AND ((c.record_type = 'product' AND c.record_id = p.id)
            OR (c.record_type = 'product_variant' AND c.record_id = v.id))
      )
    FOR UPDATE OF v;
    IF NOT FOUND THEN RAISE EXCEPTION 'A selected product variant is missing or inactive.'; END IF;
    v_qty := (v_item->>'quantity')::integer;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantity must be positive.'; END IF;
    IF v_variant.quantity_on_hand < v_qty THEN RAISE EXCEPTION 'Insufficient stock for variant %.', v_variant.name; END IF;
    IF v_variant.original_mrp IS NULL OR v_variant.original_mrp <= 0 THEN RAISE EXCEPTION 'Original MRP is not configured for variant %.', v_variant.name; END IF;
    v_price := round(v_variant.original_mrp * 100)::bigint;
    v_disc_type := coalesce(v_item->>'discount_type', 'none');
    v_disc_value := coalesce((v_item->>'discount_value')::numeric, 0);
    v_line_gross := v_price * v_qty;
    IF v_disc_type = 'none' THEN v_unit_discount := 0;
    ELSIF v_disc_type = 'percent' THEN
      IF v_disc_value < 0 OR v_disc_value > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.'; END IF;
      v_unit_discount := round(v_line_gross * v_disc_value / 100);
    ELSIF v_disc_type = 'fixed' THEN
      IF v_disc_value < 0 OR v_disc_value > v_line_gross THEN RAISE EXCEPTION 'Fixed line discount exceeds line value.'; END IF;
      v_unit_discount := round(v_disc_value);
    ELSE RAISE EXCEPTION 'Invalid product discount type.';
    END IF;
    v_subtotal := v_subtotal + v_line_gross;
    v_total_item_discounts := v_total_item_discounts + v_unit_discount;
    IF v_line_gross - v_unit_discount > 0 THEN v_last_eligible := v_i; END IF;
    v_cost := coalesce(v_variant.average_cost_paise, 0);
    v_total_cogs := v_total_cogs + v_cost * v_qty;
  END LOOP;
  v_net_before_order := v_subtotal - v_total_item_discounts;
  IF v_order_discount < 0 OR v_order_discount > v_net_before_order THEN RAISE EXCEPTION 'Bill-level discount exceeds the eligible subtotal.'; END IF;
  v_total := v_net_before_order - v_order_discount;
  IF v_paid > v_total THEN RAISE EXCEPTION 'Payment exceeds the invoice total.'; END IF;

  INSERT INTO public.invoices(customer_type, customer_name, customer_phone, customer_email, customer_id, invoice_date, status,
    grand_total_paise, payment_method, payment_status, amount_paid_paise, discount_total_paise, cogs_paise,
    gross_profit_paise, idempotency_key)
  VALUES (v_type, v_name, v_phone, v_email, v_customer_id, current_date, 'draft', v_total, v_payment_method,
    CASE WHEN v_paid = 0 THEN 'unpaid' WHEN v_paid = v_total THEN 'paid' ELSE 'partial' END,
    v_paid, v_total_item_discounts + v_order_discount, v_total_cogs, v_total - v_total_cogs, p_idempotency_key)
  RETURNING id INTO v_invoice_id;

  v_i := 0;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_payload->'lines') WITH ORDINALITY AS x(value, ord) ORDER BY ord LOOP
    v_i := v_i + 1;
    SELECT * INTO v_variant FROM public.product_variants WHERE id = (v_item->>'variant_id')::uuid FOR UPDATE;
    v_qty := (v_item->>'quantity')::integer;
    v_price := round(v_variant.original_mrp * 100)::bigint;
    v_disc_type := coalesce(v_item->>'discount_type', 'none');
    v_disc_value := coalesce((v_item->>'discount_value')::numeric, 0);
    v_line_gross := v_price * v_qty;
    v_unit_discount := CASE WHEN v_disc_type = 'percent' THEN round(v_line_gross * v_disc_value / 100) WHEN v_disc_type = 'fixed' THEN round(v_disc_value) ELSE 0 END;
    v_net_line := v_line_gross - v_unit_discount;
    IF v_i = v_last_eligible THEN v_order_alloc := v_order_discount - v_allocated;
    ELSIF v_net_before_order = 0 THEN v_order_alloc := 0;
    ELSE v_order_alloc := floor(v_order_discount * v_net_line::numeric / v_net_before_order)::bigint;
    END IF;
    v_allocated := v_allocated + v_order_alloc;
    v_cost := coalesce(v_variant.average_cost_paise, 0);
    INSERT INTO public.invoice_lines(invoice_id, product_id, variant_id, product_name_snapshot, mrp_snapshot_paise,
      unit_price_snapshot_paise, quantity, subtotal_paise, display_order, line_discount_type, line_discount_value,
      line_discount_paise, order_discount_paise, unit_cost_snapshot_paise, net_subtotal_paise)
    SELECT v_invoice_id, p.id, v_variant.id, p.name || ' - ' || v_variant.name, round(v_variant.original_mrp*100)::bigint,
      v_price, v_qty, v_line_gross, v_i, v_disc_type, v_disc_value, v_unit_discount, v_order_alloc, v_cost,
      v_net_line - v_order_alloc
    FROM public.products p WHERE p.id = v_variant.product_id;
    v_prev := v_variant.quantity_on_hand;
    PERFORM set_config('isth.stock_write', 'on', true);
    UPDATE public.product_variants SET quantity_on_hand = quantity_on_hand - v_qty, updated_at = now() WHERE id = v_variant.id;
    INSERT INTO public.stock_movements(variant_id, movement_type, quantity_delta, previous_quantity, updated_quantity,
      unit_cost_paise, reference_type, reference_id, reason, actor_id)
    VALUES (v_variant.id, 'sale', -v_qty, v_prev, v_prev - v_qty, v_cost, 'invoice', v_invoice_id, 'Sale finalized', auth.uid());
  END LOOP;
  IF v_paid > 0 THEN
    INSERT INTO public.payments(invoice_id, amount_paise, payment_method, created_by)
    VALUES (v_invoice_id, v_paid, v_payment_method, auth.uid());
  END IF;
  UPDATE public.invoices SET status = 'finalized', finalized_at = now() WHERE id = v_invoice_id;
  UPDATE public.sale_idempotency SET invoice_id = v_invoice_id WHERE idempotency_key = p_idempotency_key;
  RETURN v_invoice_id;
END;
$$;
REVOKE ALL ON FUNCTION public.finalize_sale(jsonb,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_sale(jsonb,uuid) TO authenticated;
