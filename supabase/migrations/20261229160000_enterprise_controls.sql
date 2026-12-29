-- ISTH Enterprise Controls
-- Additive migration only. Existing financial rows and the original sale engine are preserved.

CREATE OR REPLACE FUNCTION public.isth_financial_year_code(p_date date)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT lpad((extract(year FROM p_date)::integer - CASE WHEN extract(month FROM p_date) < 4 THEN 1 ELSE 0 END)::text, 2, '0');
$$;

ALTER TABLE public.invoices
  ADD COLUMN IF NOT EXISTS invoice_category_code text NOT NULL DEFAULT 'RT',
  ADD COLUMN IF NOT EXISTS financial_year_code text,
  ADD COLUMN IF NOT EXISTS invoice_sequence_number integer,
  ADD COLUMN IF NOT EXISTS actual_sale_date date,
  ADD COLUMN IF NOT EXISTS payment_date timestamptz,
  ADD COLUMN IF NOT EXISTS modified_at timestamptz NOT NULL DEFAULT now(),
  ADD COLUMN IF NOT EXISTS historical_entry boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS historical_inventory_method text NOT NULL DEFAULT 'apply_current',
  ADD COLUMN IF NOT EXISTS inventory_applied boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS report_excluded boolean NOT NULL DEFAULT false;

SELECT set_config('isth.controlled_write', 'on', false);
UPDATE public.invoices
SET actual_sale_date = coalesce(actual_sale_date, invoice_date, current_date),
    financial_year_code = coalesce(financial_year_code, public.isth_financial_year_code(coalesce(invoice_date, current_date))),
    modified_at = coalesce(modified_at, created_at, now())
WHERE actual_sale_date IS NULL OR financial_year_code IS NULL;
SELECT set_config('isth.controlled_write', 'off', false);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'invoices_category_code_check') THEN
    ALTER TABLE public.invoices ADD CONSTRAINT invoices_category_code_check CHECK (invoice_category_code IN ('RT','CG','EV','EX','SMP','SH'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'invoices_historical_method_check') THEN
    ALTER TABLE public.invoices ADD CONSTRAINT invoices_historical_method_check CHECK (historical_inventory_method IN ('apply_current','record_only','reconciled'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.invoice_sequences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  financial_year_code text NOT NULL CHECK (financial_year_code ~ '^[0-9]{2}$'),
  category_code text NOT NULL CHECK (category_code IN ('RT','CG','EV','EX','SMP','SH')),
  last_sequence_number integer NOT NULL DEFAULT 0 CHECK (last_sequence_number >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(financial_year_code, category_code)
);

CREATE TABLE IF NOT EXISTS public.invoice_sequence_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  financial_year_code text NOT NULL,
  category_code text NOT NULL CHECK (category_code IN ('RT','CG','EV','EX','SMP','SH')),
  sequence_number integer NOT NULL CHECK (sequence_number > 0),
  invoice_number text NOT NULL UNIQUE,
  invoice_id uuid REFERENCES public.invoices(id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued','cancelled','void')),
  cancellation_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  cancelled_at timestamptz,
  UNIQUE(financial_year_code, category_code, sequence_number)
);

CREATE TABLE IF NOT EXISTS public.record_controls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  record_type text NOT NULL CHECK (record_type IN ('invoice','product','product_variant','customer','supplier','purchase_order','expense','payment','stock_movement')),
  record_id uuid NOT NULL,
  visibility_status text NOT NULL DEFAULT 'visible' CHECK (visibility_status IN ('visible','hidden','archived')),
  report_excluded boolean NOT NULL DEFAULT false,
  hidden_at timestamptz,
  hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  hide_reason text,
  restored_at timestamptz,
  restored_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(record_type, record_id)
);

CREATE TABLE IF NOT EXISTS public.record_control_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  record_type text NOT NULL,
  record_id uuid NOT NULL,
  action text NOT NULL CHECK (action IN ('hidden','restored','report_excluded','report_included','archived')),
  reason text,
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  occurred_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.user_roles (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('owner','administrator','billing_staff','inventory_manager','accountant','read_only_viewer')),
  is_active boolean NOT NULL DEFAULT true,
  assigned_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.custom_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 100),
  category_type text NOT NULL CHECK (category_type IN ('product','expense','purchase','other')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(category_type, name)
);

CREATE TABLE IF NOT EXISTS public.backup_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  export_type text NOT NULL CHECK (export_type IN ('full','selected','import_merge','import_restore')),
  file_name text,
  schema_version text NOT NULL DEFAULT '20261229160000',
  application_version text,
  record_counts jsonb NOT NULL DEFAULT '{}'::jsonb,
  checksums jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'completed' CHECK (status IN ('started','completed','failed')),
  notes text,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS invoices_transaction_date_idx ON public.invoices(actual_sale_date DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS invoices_category_fy_idx ON public.invoices(invoice_category_code, financial_year_code, invoice_sequence_number);
CREATE INDEX IF NOT EXISTS invoices_payment_date_idx ON public.invoices(payment_date DESC);
CREATE INDEX IF NOT EXISTS invoice_sequence_events_register_idx ON public.invoice_sequence_events(financial_year_code, category_code, sequence_number);
CREATE INDEX IF NOT EXISTS record_controls_visibility_idx ON public.record_controls(record_type, visibility_status, report_excluded);
CREATE INDEX IF NOT EXISTS backup_history_created_idx ON public.backup_history(created_at DESC);

CREATE OR REPLACE FUNCTION public.get_my_workspace_role()
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
  SELECT coalesce(
    (SELECT ur.role FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.is_active LIMIT 1),
    (SELECT CASE WHEN ap.role = 'super_admin' THEN 'owner' ELSE 'administrator' END FROM public.admin_profiles ap WHERE ap.user_id = auth.uid() AND ap.is_active LIMIT 1),
    CASE WHEN EXISTS (SELECT 1 FROM public.owner_access oa WHERE oa.user_id = auth.uid()) THEN 'owner' END
  );
$$;
CREATE OR REPLACE FUNCTION public.has_workspace_role(p_roles text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
  SELECT auth.uid() IS NOT NULL AND (public.get_my_workspace_role() = ANY(p_roles) OR public.get_my_workspace_role() = 'owner');
$$;
CREATE OR REPLACE FUNCTION public.is_workspace_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
  SELECT auth.uid() IS NOT NULL AND public.get_my_workspace_role() IS NOT NULL;
$$;
REVOKE ALL ON FUNCTION public.get_my_workspace_role() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_workspace_role(text[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_workspace_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_workspace_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_workspace_role(text[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_workspace_admin() TO authenticated;

CREATE OR REPLACE FUNCTION public.allocate_invoice_number(p_category_code text, p_transaction_date date)
RETURNS TABLE(invoice_number text, financial_year_code text, sequence_number integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET row_security = off AS $$
DECLARE v_fy text := public.isth_financial_year_code(coalesce(p_transaction_date, current_date)); v_next integer;
BEGIN
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF p_category_code NOT IN ('RT','CG','EV','EX','SMP','SH') THEN RAISE EXCEPTION 'Unsupported invoice category.'; END IF;
  INSERT INTO public.invoice_sequences(financial_year_code, category_code) VALUES (v_fy, p_category_code) ON CONFLICT (financial_year_code, category_code) DO NOTHING;
  SELECT last_sequence_number + 1 INTO v_next FROM public.invoice_sequences WHERE financial_year_code = v_fy AND category_code = p_category_code FOR UPDATE;
  UPDATE public.invoice_sequences SET last_sequence_number = v_next, updated_at = now() WHERE financial_year_code = v_fy AND category_code = p_category_code;
  RETURN QUERY SELECT format('ISTH-%s-%s/%s', p_category_code, v_fy, lpad(v_next::text, 4, '0')), v_fy, v_next;
END;
$$;
REVOKE ALL ON FUNCTION public.allocate_invoice_number(text, date) FROM PUBLIC, anon;

INSERT INTO public.invoice_sequence_events(financial_year_code, category_code, sequence_number, invoice_number, invoice_id, status, created_at)
SELECT i.financial_year_code, i.invoice_category_code, i.invoice_sequence_number, i.invoice_number, i.id,
       CASE WHEN i.cancelled_at IS NULL THEN 'issued' ELSE 'cancelled' END, coalesce(i.created_at, now())
FROM public.invoices i
WHERE i.invoice_number IS NOT NULL AND i.invoice_sequence_number IS NOT NULL
ON CONFLICT (invoice_number) DO NOTHING;

CREATE OR REPLACE FUNCTION public.assign_invoice_number()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET row_security = off AS $$
DECLARE v_number text; v_fy text; v_sequence integer; v_category text := coalesce(nullif(current_setting('isth.next_invoice_category', true), ''), coalesce(NEW.invoice_category_code, 'RT')); v_date date := coalesce(nullif(current_setting('isth.next_invoice_date', true), '')::date, coalesce(NEW.actual_sale_date, NEW.invoice_date, current_date));
BEGIN
  IF NEW.invoice_number IS NULL THEN
    SELECT a.invoice_number, a.financial_year_code, a.sequence_number INTO v_number, v_fy, v_sequence FROM public.allocate_invoice_number(v_category, v_date) a;
    NEW.invoice_number := v_number; NEW.financial_year_code := v_fy; NEW.invoice_sequence_number := v_sequence;
  END IF;
  NEW.invoice_category_code := v_category; NEW.actual_sale_date := coalesce(NEW.actual_sale_date, v_date); NEW.financial_year_code := coalesce(NEW.financial_year_code, public.isth_financial_year_code(NEW.actual_sale_date));
  RETURN NEW;
END;
$$;

-- Existing finalization remains the calculation and stock source of truth. This wrapper adds category/date semantics around it.
CREATE OR REPLACE FUNCTION public.finalize_sale_with_controls(p_payload jsonb, p_idempotency_key uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_id uuid; v_date date := coalesce(nullif(p_payload->>'actual_sale_date','')::date,current_date); v_category text := coalesce(nullif(p_payload->>'invoice_category_code',''),'RT'); v_method text := coalesce(nullif(p_payload->>'historical_inventory_method',''),CASE WHEN v_date < current_date THEN 'apply_current' ELSE 'apply_current' END); v_line record; v_prev integer;
BEGIN
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF v_category NOT IN ('RT','CG','EV','EX','SMP','SH') THEN RAISE EXCEPTION 'Invalid invoice category.'; END IF;
  IF v_method NOT IN ('apply_current','record_only','reconciled') THEN RAISE EXCEPTION 'Invalid historical inventory method.'; END IF;
  PERFORM set_config('isth.next_invoice_category', v_category, true); PERFORM set_config('isth.next_invoice_date', v_date::text, true);
  v_id := public.finalize_sale(p_payload, p_idempotency_key);
  PERFORM set_config('isth.controlled_write', 'on', true);
  UPDATE public.invoices SET invoice_category_code = v_category, actual_sale_date = v_date, invoice_date = v_date, financial_year_code = public.isth_financial_year_code(v_date), historical_entry = v_date < current_date, historical_inventory_method = v_method, payment_date = CASE WHEN amount_paid_paise > 0 THEN coalesce(payment_date, now()) END, modified_at = now() WHERE id = v_id;
  IF v_date < current_date AND v_method = 'record_only' THEN
    FOR v_line IN SELECT variant_id, quantity, unit_cost_snapshot_paise FROM public.invoice_lines WHERE invoice_id = v_id AND variant_id IS NOT NULL LOOP
      SELECT quantity_on_hand INTO v_prev FROM public.product_variants WHERE id = v_line.variant_id FOR UPDATE;
      PERFORM set_config('isth.stock_write', 'on', true);
      UPDATE public.product_variants SET quantity_on_hand = quantity_on_hand + v_line.quantity, updated_at = now() WHERE id = v_line.variant_id;
      INSERT INTO public.stock_movements(variant_id, movement_type, quantity_delta, previous_quantity, updated_quantity, unit_cost_paise, reference_type, reference_id, reason, actor_id) VALUES (v_line.variant_id, 'adjustment', v_line.quantity, v_prev, v_prev + v_line.quantity, v_line.unit_cost_snapshot_paise, 'historical_reconciliation', v_id, 'Historical entry recorded without changing current available stock', auth.uid());
    END LOOP;
    PERFORM set_config('isth.controlled_write', 'on', true);
    UPDATE public.invoices SET inventory_applied = false, modified_at = now() WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.finalize_sale_with_controls(jsonb, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_sale_with_controls(jsonb, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_record_visibility(p_record_type text, p_record_id uuid, p_visibility text, p_report_excluded boolean DEFAULT false, p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_old public.record_controls%ROWTYPE; v_action text;
BEGIN
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF p_visibility NOT IN ('visible','hidden','archived') THEN RAISE EXCEPTION 'Unsupported visibility status.'; END IF;
  SELECT * INTO v_old FROM public.record_controls WHERE record_type = p_record_type AND record_id = p_record_id;
  v_action := CASE WHEN p_visibility = 'hidden' THEN 'hidden' WHEN p_visibility = 'archived' THEN 'archived' WHEN p_report_excluded THEN 'report_excluded' ELSE 'restored' END;
  INSERT INTO public.record_controls(record_type, record_id, visibility_status, report_excluded, hidden_at, hidden_by, hide_reason, restored_at, restored_by, updated_at)
  VALUES (p_record_type, p_record_id, p_visibility, p_report_excluded, CASE WHEN p_visibility = 'hidden' THEN now() END, CASE WHEN p_visibility = 'hidden' THEN auth.uid() END, CASE WHEN p_visibility = 'hidden' THEN nullif(trim(p_reason),'') END, CASE WHEN p_visibility = 'visible' AND coalesce(v_old.visibility_status,'visible') <> 'visible' THEN now() END, CASE WHEN p_visibility = 'visible' AND coalesce(v_old.visibility_status,'visible') <> 'visible' THEN auth.uid() END, now())
  ON CONFLICT (record_type, record_id) DO UPDATE SET visibility_status = EXCLUDED.visibility_status, report_excluded = EXCLUDED.report_excluded, updated_at = now(), restored_at = CASE WHEN EXCLUDED.visibility_status = 'visible' THEN now() ELSE record_controls.restored_at END, restored_by = CASE WHEN EXCLUDED.visibility_status = 'visible' THEN auth.uid() ELSE record_controls.restored_by END, hidden_at = CASE WHEN EXCLUDED.visibility_status = 'hidden' THEN coalesce(record_controls.hidden_at, now()) ELSE record_controls.hidden_at END, hidden_by = CASE WHEN EXCLUDED.visibility_status = 'hidden' THEN auth.uid() ELSE record_controls.hidden_by END, hide_reason = CASE WHEN EXCLUDED.visibility_status = 'hidden' THEN EXCLUDED.hide_reason ELSE record_controls.hide_reason END;
  INSERT INTO public.record_control_history(record_type, record_id, action, reason, actor_id) VALUES (p_record_type, p_record_id, v_action, nullif(trim(p_reason),''), auth.uid());
  IF p_record_type = 'invoice' THEN PERFORM set_config('isth.controlled_write', 'on', true); UPDATE public.invoices SET report_excluded = p_report_excluded, modified_at = now() WHERE id = p_record_id; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_record_visibility(text, uuid, text, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_record_visibility(text, uuid, text, boolean, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_invoice(p_invoice_id uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v public.invoices%ROWTYPE; l record; v_prev integer;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','accountant']) THEN RAISE EXCEPTION 'Not authorized to cancel invoices.'; END IF;
  IF nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A cancellation reason is required.'; END IF;
  SELECT * INTO v FROM public.invoices WHERE id = p_invoice_id FOR UPDATE;
  IF NOT FOUND OR v.status <> 'finalized' OR v.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'Only an active finalized invoice can be cancelled.'; END IF;
  PERFORM set_config('isth.controlled_write','on',true);
  UPDATE public.invoices SET cancelled_at = now(), cancellation_reason = p_reason, modified_at = now() WHERE id = p_invoice_id;
  UPDATE public.invoice_sequence_events SET status = 'cancelled', cancellation_reason = p_reason, cancelled_at = now() WHERE invoice_id = p_invoice_id;
  IF v.inventory_applied THEN
    FOR l IN SELECT variant_id, quantity, unit_cost_snapshot_paise FROM public.invoice_lines WHERE invoice_id = p_invoice_id AND variant_id IS NOT NULL LOOP
      SELECT quantity_on_hand INTO v_prev FROM public.product_variants WHERE id = l.variant_id FOR UPDATE;
      PERFORM set_config('isth.stock_write','on',true);
      UPDATE public.product_variants SET quantity_on_hand = quantity_on_hand + l.quantity, updated_at = now() WHERE id = l.variant_id;
      INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,unit_cost_paise,reference_type,reference_id,reason,actor_id) VALUES(l.variant_id,'customer_return',l.quantity,v_prev,v_prev+l.quantity,l.unit_cost_snapshot_paise,'invoice_cancellation',p_invoice_id,p_reason,auth.uid());
    END LOOP;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_invoice(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_invoice(uuid,text) TO authenticated;

CREATE OR REPLACE VIEW public.invoice_register AS
SELECT i.id, i.invoice_number, i.invoice_category_code AS category_code, i.financial_year_code, i.invoice_date, i.actual_sale_date, i.created_at AS record_created_at, i.modified_at, i.customer_name, i.grand_total_paise AS total_amount_paise, i.discount_total_paise, i.payment_status, CASE WHEN i.cancelled_at IS NULL THEN 'issued' ELSE 'cancelled' END AS record_status, coalesce(rc.visibility_status,'visible') AS visibility_status, coalesce(rc.report_excluded,i.report_excluded,false) AS report_excluded, i.cancelled_at, i.cancellation_reason FROM public.invoices i LEFT JOIN public.record_controls rc ON rc.record_type = 'invoice' AND rc.record_id = i.id;

DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['invoice_sequences','invoice_sequence_events','record_controls','record_control_history','user_roles','custom_categories','backup_history'] LOOP EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t); EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',t||'_workspace_select',t); EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING(public.is_workspace_admin())',t||'_workspace_select',t); END LOOP; END $$;
CREATE POLICY backup_history_workspace_insert ON public.backup_history FOR INSERT TO authenticated WITH CHECK(public.is_workspace_admin() AND created_by = auth.uid());
CREATE POLICY custom_categories_workspace_write ON public.custom_categories FOR ALL TO authenticated USING(public.is_workspace_admin()) WITH CHECK(public.is_workspace_admin());
CREATE POLICY record_controls_workspace_write ON public.record_controls FOR ALL TO authenticated USING(public.is_workspace_admin()) WITH CHECK(public.is_workspace_admin());
CREATE POLICY record_control_history_workspace_insert ON public.record_control_history FOR INSERT TO authenticated WITH CHECK(public.is_workspace_admin() AND actor_id = auth.uid());
CREATE POLICY user_roles_self_select ON public.user_roles FOR SELECT TO authenticated USING(user_id = auth.uid() OR public.get_my_workspace_role() = 'owner');
REVOKE ALL PRIVILEGES ON TABLE public.invoice_sequences, public.invoice_sequence_events, public.record_controls, public.record_control_history, public.user_roles, public.custom_categories, public.backup_history FROM anon, authenticated;
GRANT SELECT ON TABLE public.invoice_sequences, public.invoice_sequence_events, public.record_controls, public.record_control_history, public.user_roles, public.custom_categories, public.backup_history TO authenticated;
GRANT INSERT ON public.backup_history TO authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.invoices, public.invoice_lines FROM authenticated;
GRANT SELECT ON public.invoice_register TO authenticated;
COMMENT ON TABLE public.invoice_sequences IS 'Atomic per-category Indian financial-year invoice counters; never edit directly.';
COMMENT ON TABLE public.record_controls IS 'Reversible presentation visibility and reporting exclusion state; source records are retained.';
COMMENT ON TABLE public.backup_history IS 'Metadata for export and restore operations; payloads stay in private storage or owner-controlled downloads.';
