-- Additive catalogue schema and protected inventory operations for ISTH.
-- Prices remain exact: original_mrp is NUMERIC INR; legacy paise columns are retained
-- for invoice and reporting compatibility. Existing invoice snapshots are never rewritten.

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS collection_name text;

ALTER TABLE public.product_variants
  ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'PERFUME',
  ADD COLUMN IF NOT EXISTS original_mrp numeric(12,2);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'product_variants_category_check') THEN
    ALTER TABLE public.product_variants ADD CONSTRAINT product_variants_category_check
      CHECK (category IN ('PERFUME','ML','OIL'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'product_variants_original_mrp_positive') THEN
    ALTER TABLE public.product_variants ADD CONSTRAINT product_variants_original_mrp_positive
      CHECK (original_mrp IS NULL OR original_mrp > 0);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'product_variants_size_ml_positive') THEN
    ALTER TABLE public.product_variants ADD CONSTRAINT product_variants_size_ml_positive
      CHECK (size_ml IS NULL OR size_ml > 0);
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS product_variants_product_name_ci_unique_idx
  ON public.product_variants(product_id, lower(name));
CREATE UNIQUE INDEX IF NOT EXISTS custom_categories_type_name_ci_unique_idx
  ON public.custom_categories(category_type, lower(name));

CREATE OR REPLACE FUNCTION public.sync_variant_original_mrp()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.original_mrp IS NULL AND NEW.mrp_paise IS NOT NULL THEN
    NEW.original_mrp := NEW.mrp_paise::numeric / 100;
  ELSIF TG_OP = 'UPDATE'
    AND NEW.mrp_paise IS DISTINCT FROM OLD.mrp_paise
    AND NEW.original_mrp IS NOT DISTINCT FROM OLD.original_mrp THEN
    NEW.original_mrp := CASE WHEN NEW.mrp_paise IS NULL THEN NULL ELSE NEW.mrp_paise::numeric / 100 END;
  END IF;
  IF NEW.original_mrp IS NULL THEN
    NEW.mrp_paise := NULL;
  ELSE
    IF NEW.original_mrp <= 0 THEN RAISE EXCEPTION 'Original MRP must be greater than zero when configured.'; END IF;
    NEW.mrp_paise := round(NEW.original_mrp * 100)::bigint;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS product_variants_original_mrp_sync_trg ON public.product_variants;
CREATE TRIGGER product_variants_original_mrp_sync_trg
  BEFORE INSERT OR UPDATE OF original_mrp, mrp_paise ON public.product_variants
  FOR EACH ROW EXECUTE FUNCTION public.sync_variant_original_mrp();

-- Backfill variants from the existing MRP field only; discounted B2B/D2C prices are
-- deliberately not interpreted as original MRP.
UPDATE public.product_variants
SET original_mrp = mrp_paise::numeric / 100
WHERE original_mrp IS NULL AND mrp_paise > 0;

INSERT INTO public.custom_categories(name, category_type, is_active)
VALUES ('PERFUME','product',true), ('ML','product',true), ('OIL','product',true)
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.save_catalogue_variant(
  p_product_id uuid,
  p_product_name text,
  p_product_category text,
  p_collection_name text,
  p_variant_id uuid,
  p_variant_name text,
  p_variant_category text,
  p_size_ml numeric,
  p_original_mrp numeric,
  p_sku text,
  p_reorder_level integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, auth SET row_security = off AS $$
DECLARE
  v_product_id uuid := p_product_id;
  v_variant_id uuid := p_variant_id;
  v_old_price numeric(12,2);
  v_name_conflict uuid;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN
    RAISE EXCEPTION 'Not authorized to manage inventory catalogue records.';
  END IF;
  IF nullif(trim(p_product_name),'') IS NULL OR length(trim(p_product_name)) > 180
    OR nullif(trim(p_variant_name),'') IS NULL OR length(trim(p_variant_name)) > 100 THEN
    RAISE EXCEPTION 'Product and variant names are required and must fit the catalogue limits.';
  END IF;
  IF p_product_category NOT IN ('PERFUME','ML','OIL') OR p_variant_category NOT IN ('PERFUME','ML','OIL') THEN
    RAISE EXCEPTION 'Choose PERFUME, ML, or OIL for the product and variant category.';
  END IF;
  IF p_size_ml IS NOT NULL AND p_size_ml <= 0 THEN RAISE EXCEPTION 'Variant size must be greater than zero.'; END IF;
  IF p_original_mrp IS NOT NULL AND p_original_mrp <= 0 THEN RAISE EXCEPTION 'Original MRP must be greater than zero when configured.'; END IF;
  IF p_reorder_level IS NULL OR p_reorder_level < 0 THEN RAISE EXCEPTION 'Stock threshold cannot be negative.'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(lower(trim(p_product_name)), 0));
  IF v_product_id IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id=v_product_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
    SELECT id INTO v_name_conflict FROM public.products
      WHERE lower(name)=lower(trim(p_product_name)) AND id<>v_product_id AND archived_at IS NULL LIMIT 1;
    IF v_name_conflict IS NOT NULL THEN RAISE EXCEPTION 'Another active product already uses this name.'; END IF;
    UPDATE public.products SET name=trim(p_product_name), category=p_product_category,
      collection_name=nullif(trim(p_collection_name),''), active=true, archived_at=NULL, updated_at=now()
      WHERE id=v_product_id;
  ELSE
    SELECT id INTO v_product_id FROM public.products
      WHERE lower(name)=lower(trim(p_product_name)) AND archived_at IS NULL
      ORDER BY created_at LIMIT 1 FOR UPDATE;
    IF v_product_id IS NULL THEN
      INSERT INTO public.products(name, category, collection_name, active, mrp_paise)
      VALUES (trim(p_product_name), p_product_category, nullif(trim(p_collection_name),''), true,
        CASE WHEN p_size_ml IS NULL OR p_size_ml=50 THEN round(p_original_mrp*100)::bigint ELSE NULL END)
      RETURNING id INTO v_product_id;
    ELSE
      UPDATE public.products SET category=p_product_category,
        collection_name=coalesce(nullif(trim(p_collection_name),''),collection_name), active=true, updated_at=now()
        WHERE id=v_product_id;
    END IF;
  END IF;

  IF v_variant_id IS NOT NULL THEN
    SELECT original_mrp INTO v_old_price FROM public.product_variants
      WHERE id=v_variant_id AND product_id=v_product_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Variant does not belong to the selected product.'; END IF;
  ELSE
    SELECT id, original_mrp INTO v_variant_id, v_old_price FROM public.product_variants
      WHERE product_id=v_product_id AND lower(name)=lower(trim(p_variant_name)) LIMIT 1 FOR UPDATE;
  END IF;
  IF p_original_mrp IS DISTINCT FROM v_old_price
    AND NOT public.has_workspace_role(ARRAY['owner','administrator']) THEN
    RAISE EXCEPTION 'Only an owner or administrator may set or change original MRP.';
  END IF;

  IF v_variant_id IS NULL THEN
    INSERT INTO public.product_variants(product_id,name,category,size_ml,original_mrp,sku,reorder_level,is_active)
    VALUES(v_product_id,trim(p_variant_name),p_variant_category,p_size_ml,p_original_mrp,
      nullif(trim(p_sku),''),p_reorder_level,true) RETURNING id INTO v_variant_id;
  ELSE
    UPDATE public.product_variants SET name=trim(p_variant_name),category=p_variant_category,size_ml=p_size_ml,
      original_mrp=p_original_mrp,sku=coalesce(nullif(trim(p_sku),''),sku),reorder_level=p_reorder_level,
      is_active=true,updated_at=now() WHERE id=v_variant_id;
  END IF;
  IF p_size_ml IS NULL OR p_size_ml=50 THEN
    UPDATE public.products SET mrp_paise=CASE WHEN p_original_mrp IS NULL THEN NULL ELSE round(p_original_mrp*100)::bigint END
      WHERE id=v_product_id;
  END IF;
  RETURN jsonb_build_object('product_id',v_product_id,'variant_id',v_variant_id,
    'product_name',trim(p_product_name),'variant_name',trim(p_variant_name),'original_mrp',p_original_mrp);
END;
$$;
REVOKE ALL ON FUNCTION public.save_catalogue_variant(uuid,text,text,text,uuid,text,text,numeric,numeric,text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_catalogue_variant(uuid,text,text,text,uuid,text,text,numeric,numeric,text,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_catalogue_visibility(
  p_record_type text, p_record_id uuid, p_visibility text, p_reason text
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, auth SET row_security = off AS $$
DECLARE v_action text;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN
    RAISE EXCEPTION 'Not authorized to change inventory visibility.';
  END IF;
  IF p_record_type NOT IN ('product','product_variant') OR p_visibility NOT IN ('visible','hidden','archived') THEN
    RAISE EXCEPTION 'Unsupported catalogue visibility operation.';
  END IF;
  IF nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A reason is required.'; END IF;
  IF p_record_type='product' AND NOT EXISTS(SELECT 1 FROM public.products WHERE id=p_record_id) THEN RAISE EXCEPTION 'Product not found.'; END IF;
  IF p_record_type='product_variant' AND NOT EXISTS(SELECT 1 FROM public.product_variants WHERE id=p_record_id) THEN RAISE EXCEPTION 'Product variant not found.'; END IF;
  v_action := CASE WHEN p_visibility='hidden' THEN 'hidden' WHEN p_visibility='archived' THEN 'archived' ELSE 'restored' END;
  INSERT INTO public.record_controls(record_type,record_id,visibility_status,report_excluded,hidden_at,hidden_by,hide_reason,restored_at,restored_by,updated_at)
  VALUES(p_record_type,p_record_id,p_visibility,false,CASE WHEN p_visibility='hidden' THEN now() END,
    CASE WHEN p_visibility='hidden' THEN auth.uid() END,CASE WHEN p_visibility='hidden' THEN trim(p_reason) END,
    CASE WHEN p_visibility='visible' THEN now() END,CASE WHEN p_visibility='visible' THEN auth.uid() END,now())
  ON CONFLICT(record_type,record_id) DO UPDATE SET visibility_status=EXCLUDED.visibility_status,
    report_excluded=false,updated_at=now(),
    hidden_at=CASE WHEN EXCLUDED.visibility_status='hidden' THEN coalesce(record_controls.hidden_at,now()) ELSE record_controls.hidden_at END,
    hidden_by=CASE WHEN EXCLUDED.visibility_status='hidden' THEN auth.uid() ELSE record_controls.hidden_by END,
    hide_reason=CASE WHEN EXCLUDED.visibility_status='hidden' THEN EXCLUDED.hide_reason ELSE record_controls.hide_reason END,
    restored_at=CASE WHEN EXCLUDED.visibility_status='visible' THEN now() ELSE record_controls.restored_at END,
    restored_by=CASE WHEN EXCLUDED.visibility_status='visible' THEN auth.uid() ELSE record_controls.restored_by END;
  INSERT INTO public.record_control_history(record_type,record_id,action,reason,actor_id)
    VALUES(p_record_type,p_record_id,v_action,trim(p_reason),auth.uid());
END;
$$;
REVOKE ALL ON FUNCTION public.set_catalogue_visibility(text,uuid,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_catalogue_visibility(text,uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.purge_unused_catalogue_product(p_product_id uuid,p_confirm_name text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, auth SET row_security = off AS $$
DECLARE v_name text; v_variant_ids uuid[]; v_deleted integer;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator']) THEN
    RAISE EXCEPTION 'Only an owner or administrator may permanently delete a catalogue product.';
  END IF;
  SELECT name INTO v_name FROM public.products WHERE id=p_product_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
  IF p_confirm_name IS NULL OR trim(p_confirm_name)<>v_name THEN RAISE EXCEPTION 'The exact product name did not match; nothing was deleted.'; END IF;
  SELECT array_agg(id) INTO v_variant_ids FROM public.product_variants WHERE product_id=p_product_id;
  IF EXISTS(SELECT 1 FROM public.invoice_lines WHERE product_id=p_product_id)
    OR EXISTS(SELECT 1 FROM public.invoice_lines WHERE variant_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])))
    OR EXISTS(SELECT 1 FROM public.purchase_order_lines WHERE variant_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])))
    OR EXISTS(SELECT 1 FROM public.stock_movements WHERE variant_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])))
    OR EXISTS(SELECT 1 FROM public.inventory_cost_layers WHERE variant_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])))
    OR EXISTS(SELECT 1 FROM public.product_variants WHERE product_id=p_product_id AND quantity_on_hand<>0) THEN
    RAISE EXCEPTION 'Product has financial, stock, purchase, or costing history and must be retained.';
  END IF;
  DELETE FROM public.record_control_history WHERE record_type IN ('product','product_variant')
    AND (record_id=p_product_id OR record_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])));
  DELETE FROM public.record_controls WHERE record_type IN ('product','product_variant')
    AND (record_id=p_product_id OR record_id=ANY(coalesce(v_variant_ids,'{}'::uuid[])));
  DELETE FROM public.product_variants WHERE product_id=p_product_id;
  DELETE FROM public.products WHERE id=p_product_id;
  GET DIAGNOSTICS v_deleted=ROW_COUNT;
  IF v_deleted<>1 THEN RAISE EXCEPTION 'Database did not confirm product deletion.'; END IF;
  DELETE FROM public.audit_logs WHERE (table_name='products' AND record_id=p_product_id::text)
    OR (table_name='product_variants' AND record_id=ANY(SELECT unnest(coalesce(v_variant_ids,'{}'::uuid[]))::text));
  RETURN jsonb_build_object('deleted',true,'product_id',p_product_id,'product_name',v_name,'variant_count',coalesce(array_length(v_variant_ids,1),0));
END;
$$;
REVOKE ALL ON FUNCTION public.purge_unused_catalogue_product(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_unused_catalogue_product(uuid,text) TO authenticated;

-- Keep the existing invoice pipeline, but make the database read the undiscounted
-- variant original_mrp for both customer types. Discounts remain invoice snapshots.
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

DO $$
DECLARE v_table text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
    FOREACH v_table IN ARRAY ARRAY['products','product_variants','custom_categories','record_controls','stock_movements'] LOOP
      IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename=v_table) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I',v_table);
      END IF;
    END LOOP;
  END IF;
END $$;
