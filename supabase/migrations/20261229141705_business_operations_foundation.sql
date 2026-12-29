-- ISTH Business Management System: additive foundation over the existing invoice schema.
-- Currency is stored as integer paise; stock and financial writes are owner-gated.

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS sku text,
  ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'Uncategorized',
  ADD COLUMN IF NOT EXISTS archived_at timestamptz;
CREATE UNIQUE INDEX IF NOT EXISTS products_sku_unique_idx ON public.products(sku) WHERE sku IS NOT NULL;

ALTER TABLE public.invoices
  ADD COLUMN IF NOT EXISTS invoice_number text,
  ADD COLUMN IF NOT EXISTS customer_id uuid,
  ADD COLUMN IF NOT EXISTS customer_email text,
  ADD COLUMN IF NOT EXISTS payment_method text,
  ADD COLUMN IF NOT EXISTS payment_status text NOT NULL DEFAULT 'unpaid',
  ADD COLUMN IF NOT EXISTS amount_paid_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS discount_total_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS cogs_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS gross_profit_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS idempotency_key uuid,
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancellation_reason text;

ALTER TABLE public.invoice_lines
  ADD COLUMN IF NOT EXISTS variant_id uuid,
  ADD COLUMN IF NOT EXISTS line_discount_type text NOT NULL DEFAULT 'none',
  ADD COLUMN IF NOT EXISTS line_discount_value numeric(12,4) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS line_discount_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS order_discount_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS unit_cost_snapshot_paise bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS net_subtotal_paise bigint NOT NULL DEFAULT 0;

ALTER TABLE public.invoices
  ADD CONSTRAINT invoices_payment_status_check CHECK (payment_status IN ('unpaid','partial','paid','refunded')),
  ADD CONSTRAINT invoices_amount_paid_nonnegative CHECK (amount_paid_paise >= 0),
  ADD CONSTRAINT invoices_discount_nonnegative CHECK (discount_total_paise >= 0),
  ADD CONSTRAINT invoices_cogs_nonnegative CHECK (cogs_paise >= 0);
ALTER TABLE public.invoice_lines
  ADD CONSTRAINT invoice_lines_discount_type_check CHECK (line_discount_type IN ('none','percent','fixed')),
  ADD CONSTRAINT invoice_lines_discount_nonnegative CHECK (line_discount_paise >= 0 AND order_discount_paise >= 0),
  ADD CONSTRAINT invoice_lines_cost_nonnegative CHECK (unit_cost_snapshot_paise >= 0),
  ADD CONSTRAINT invoice_lines_net_nonnegative CHECK (net_subtotal_paise >= 0);

CREATE TABLE IF NOT EXISTS public.customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 180),
  phone text,
  phone_normalized text,
  email text,
  address text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  archived_at timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS customers_phone_normalized_unique_idx
  ON public.customers(phone_normalized) WHERE phone_normalized IS NOT NULL AND archived_at IS NULL;

ALTER TABLE public.invoices
  ADD CONSTRAINT invoices_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.product_variants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 100),
  sku text UNIQUE,
  barcode text,
  size_ml numeric(10,2),
  mrp_paise bigint CHECK (mrp_paise IS NULL OR mrp_paise >= 0),
  b2b_price_paise bigint CHECK (b2b_price_paise IS NULL OR b2b_price_paise >= 0),
  d2c_price_paise bigint CHECK (d2c_price_paise IS NULL OR d2c_price_paise >= 0),
  average_cost_paise bigint NOT NULL DEFAULT 0 CHECK (average_cost_paise >= 0),
  quantity_on_hand integer NOT NULL DEFAULT 0 CHECK (quantity_on_hand >= 0),
  reorder_level integer NOT NULL DEFAULT 0 CHECK (reorder_level >= 0),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(product_id, name)
);
CREATE INDEX IF NOT EXISTS product_variants_product_idx ON public.product_variants(product_id);
CREATE INDEX IF NOT EXISTS product_variants_stock_idx ON public.product_variants(quantity_on_hand, reorder_level) WHERE is_active;
ALTER TABLE public.invoice_lines
  ADD CONSTRAINT invoice_lines_variant_id_fkey FOREIGN KEY (variant_id) REFERENCES public.product_variants(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 180),
  contact_person text,
  phone text,
  email text,
  address text,
  category text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  archived_at timestamptz
);

CREATE TABLE IF NOT EXISTS public.purchase_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reference text NOT NULL UNIQUE,
  supplier_id uuid NOT NULL REFERENCES public.suppliers(id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','ordered','part_received','received','cancelled')),
  purchase_date date NOT NULL DEFAULT current_date,
  expected_date date,
  notes text,
  subtotal_paise bigint NOT NULL DEFAULT 0 CHECK (subtotal_paise >= 0),
  shipping_paise bigint NOT NULL DEFAULT 0 CHECK (shipping_paise >= 0),
  additional_charges_paise bigint NOT NULL DEFAULT 0 CHECK (additional_charges_paise >= 0),
  total_paise bigint NOT NULL DEFAULT 0 CHECK (total_paise >= 0),
  amount_paid_paise bigint NOT NULL DEFAULT 0 CHECK (amount_paid_paise >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.purchase_order_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_order_id uuid NOT NULL REFERENCES public.purchase_orders(id) ON DELETE RESTRICT,
  variant_id uuid NOT NULL REFERENCES public.product_variants(id) ON DELETE RESTRICT,
  quantity_ordered integer NOT NULL CHECK (quantity_ordered > 0),
  quantity_received integer NOT NULL DEFAULT 0 CHECK (quantity_received >= 0 AND quantity_received <= quantity_ordered),
  unit_cost_paise bigint NOT NULL CHECK (unit_cost_paise >= 0),
  additional_unit_cost_paise bigint NOT NULL DEFAULT 0 CHECK (additional_unit_cost_paise >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(purchase_order_id, variant_id)
);

CREATE TABLE IF NOT EXISTS public.inventory_cost_layers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  variant_id uuid NOT NULL REFERENCES public.product_variants(id) ON DELETE RESTRICT,
  purchase_order_line_id uuid REFERENCES public.purchase_order_lines(id) ON DELETE RESTRICT,
  received_at timestamptz NOT NULL DEFAULT now(),
  quantity_received integer NOT NULL CHECK (quantity_received > 0),
  quantity_remaining integer NOT NULL CHECK (quantity_remaining >= 0 AND quantity_remaining <= quantity_received),
  unit_cost_paise bigint NOT NULL CHECK (unit_cost_paise >= 0)
);
CREATE INDEX IF NOT EXISTS inventory_cost_layers_fifo_idx ON public.inventory_cost_layers(variant_id, received_at, id);

CREATE TABLE IF NOT EXISTS public.stock_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  variant_id uuid NOT NULL REFERENCES public.product_variants(id) ON DELETE RESTRICT,
  movement_type text NOT NULL CHECK (movement_type IN ('purchase_received','sale','customer_return','supplier_return','damaged','expired','sample','giveaway','adjustment','opening_stock')),
  quantity_delta integer NOT NULL CHECK (quantity_delta <> 0),
  previous_quantity integer NOT NULL CHECK (previous_quantity >= 0),
  updated_quantity integer NOT NULL CHECK (updated_quantity >= 0),
  unit_cost_paise bigint NOT NULL DEFAULT 0 CHECK (unit_cost_paise >= 0),
  reference_type text,
  reference_id uuid,
  reason text,
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (updated_quantity = previous_quantity + quantity_delta)
);
CREATE INDEX IF NOT EXISTS stock_movements_variant_time_idx ON public.stock_movements(variant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS stock_movements_reference_idx ON public.stock_movements(reference_type, reference_id);

CREATE TABLE IF NOT EXISTS public.expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 180),
  category text NOT NULL,
  amount_paise bigint NOT NULL CHECK (amount_paise > 0),
  payment_method text NOT NULL,
  expense_date date NOT NULL DEFAULT current_date,
  vendor text,
  reference text,
  description text,
  is_recurring boolean NOT NULL DEFAULT false,
  recurrence_key text,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  reversed_at timestamptz,
  reversal_reason text
);
CREATE INDEX IF NOT EXISTS expenses_date_category_idx ON public.expenses(expense_date DESC, category);
CREATE UNIQUE INDEX IF NOT EXISTS expenses_recurring_key_unique_idx ON public.expenses(recurrence_key) WHERE recurrence_key IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id uuid NOT NULL REFERENCES public.invoices(id) ON DELETE RESTRICT,
  amount_paise bigint NOT NULL CHECK (amount_paise > 0),
  payment_method text NOT NULL CHECK (length(trim(payment_method)) BETWEEN 1 AND 60),
  paid_at timestamptz NOT NULL DEFAULT now(),
  reference text,
  notes text,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS payments_invoice_time_idx ON public.payments(invoice_id, paid_at);

CREATE TABLE IF NOT EXISTS public.accounting_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id uuid NOT NULL,
  transaction_type text NOT NULL,
  account_code text NOT NULL,
  debit_paise bigint NOT NULL DEFAULT 0 CHECK (debit_paise >= 0),
  credit_paise bigint NOT NULL DEFAULT 0 CHECK (credit_paise >= 0),
  currency text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  memo text,
  posted_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CHECK ((debit_paise = 0) <> (credit_paise = 0))
);
CREATE INDEX IF NOT EXISTS accounting_entries_transaction_idx ON public.accounting_entries(transaction_id, transaction_type);
CREATE INDEX IF NOT EXISTS accounting_entries_posted_idx ON public.accounting_entries(posted_at DESC);

CREATE TABLE IF NOT EXISTS public.audit_logs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name text NOT NULL,
  record_id text NOT NULL,
  operation text NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE','REVERSAL')),
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  before_data jsonb,
  after_data jsonb
);
CREATE INDEX IF NOT EXISTS audit_logs_record_time_idx ON public.audit_logs(table_name, record_id, occurred_at DESC);

CREATE TABLE IF NOT EXISTS public.sale_idempotency (
  idempotency_key uuid PRIMARY KEY,
  invoice_id uuid REFERENCES public.invoices(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS invoices_invoice_number_unique_idx ON public.invoices(invoice_number) WHERE invoice_number IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS invoices_idempotency_key_unique_idx ON public.invoices(idempotency_key) WHERE idempotency_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS invoices_date_idx ON public.invoices(invoice_date DESC, created_at DESC);

ALTER TABLE public.business_settings
  ADD COLUMN IF NOT EXISTS timezone text NOT NULL DEFAULT 'Asia/Kolkata',
  ADD COLUMN IF NOT EXISTS costing_method text NOT NULL DEFAULT 'weighted_average',
  ADD COLUMN IF NOT EXISTS currency text NOT NULL DEFAULT 'INR',
  ADD COLUMN IF NOT EXISTS invoice_prefix text NOT NULL DEFAULT 'ISTH';
ALTER TABLE public.business_settings
  ADD CONSTRAINT business_settings_costing_method_check CHECK (costing_method = 'weighted_average'),
  ADD CONSTRAINT business_settings_currency_check CHECK (currency = 'INR');

CREATE OR REPLACE FUNCTION public.is_workspace_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, auth
SET row_security = off
AS $$
  SELECT auth.uid() IS NOT NULL AND (
    EXISTS (SELECT 1 FROM public.owner_access oa WHERE oa.user_id = auth.uid()) OR
    EXISTS (SELECT 1 FROM public.admin_profiles ap WHERE ap.user_id = auth.uid() AND ap.is_active)
  );
$$;
REVOKE ALL ON FUNCTION public.is_workspace_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_workspace_admin() TO authenticated;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'products','business_settings','invoices','invoice_lines','customers','product_variants',
    'suppliers','purchase_orders','purchase_order_lines','inventory_cost_layers','stock_movements',
    'expenses','payments','accounting_entries','sale_idempotency'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_workspace_admin_all', t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.is_workspace_admin()) WITH CHECK (public.is_workspace_admin())', t || '_workspace_admin_all', t);
  END LOOP;
  GRANT SELECT, INSERT, UPDATE ON public.products, public.business_settings, public.invoices, public.invoice_lines,
    public.customers, public.product_variants, public.suppliers, public.purchase_orders, public.purchase_order_lines, public.expenses TO authenticated;
  GRANT SELECT ON public.inventory_cost_layers, public.stock_movements, public.payments, public.accounting_entries, public.sale_idempotency TO authenticated;
  ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
  DROP POLICY IF EXISTS audit_logs_workspace_select ON public.audit_logs;
  CREATE POLICY audit_logs_workspace_select ON public.audit_logs FOR SELECT TO authenticated USING (public.is_workspace_admin());
  DROP POLICY IF EXISTS audit_logs_workspace_insert ON public.audit_logs;
  CREATE POLICY audit_logs_workspace_insert ON public.audit_logs FOR INSERT TO authenticated WITH CHECK (public.is_workspace_admin());
  GRANT SELECT ON public.audit_logs TO authenticated;

  ALTER TABLE public.owner_access ENABLE ROW LEVEL SECURITY;
  DROP POLICY IF EXISTS owner_access_self_or_admin_select ON public.owner_access;
  CREATE POLICY owner_access_self_or_admin_select ON public.owner_access FOR SELECT TO authenticated USING (user_id = auth.uid() OR public.is_workspace_admin());
  GRANT SELECT ON public.owner_access TO authenticated;
  ALTER TABLE public.admin_profiles ENABLE ROW LEVEL SECURITY;
  DROP POLICY IF EXISTS admin_profiles_workspace_select ON public.admin_profiles;
  CREATE POLICY admin_profiles_workspace_select ON public.admin_profiles FOR SELECT TO authenticated USING (user_id = auth.uid() OR public.is_workspace_admin());
  GRANT SELECT ON public.admin_profiles TO authenticated;
END $$;

CREATE OR REPLACE FUNCTION public.assign_invoice_number()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_prefix text;
BEGIN
  IF NEW.invoice_number IS NULL THEN
    SELECT invoice_prefix INTO v_prefix FROM public.business_settings WHERE id = true;
    NEW.invoice_number := coalesce(v_prefix, 'ISTH') || '-' || to_char(coalesce(NEW.invoice_date, current_date), 'YYYY') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS invoices_assign_number_trg ON public.invoices;
CREATE TRIGGER invoices_assign_number_trg BEFORE INSERT ON public.invoices FOR EACH ROW EXECUTE FUNCTION public.assign_invoice_number();

CREATE OR REPLACE FUNCTION public.guard_finalized_invoice()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_status text;
BEGIN
  IF TG_TABLE_NAME = 'invoices' THEN
    IF TG_OP = 'DELETE' AND OLD.status = 'finalized' THEN RAISE EXCEPTION 'Finalized invoices cannot be deleted; use a cancellation or credit-note workflow.'; END IF;
    IF TG_OP = 'UPDATE' AND OLD.status = 'finalized' THEN RAISE EXCEPTION 'Finalized invoices are immutable; use a correction or reversal workflow.'; END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  IF TG_OP = 'INSERT' THEN
    SELECT status INTO v_status FROM public.invoices WHERE id = NEW.invoice_id;
  ELSE
    SELECT status INTO v_status FROM public.invoices WHERE id = OLD.invoice_id;
  END IF;
  IF v_status = 'finalized' THEN RAISE EXCEPTION 'Lines for a finalized invoice are immutable.'; END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;
DROP TRIGGER IF EXISTS invoices_immutable_trg ON public.invoices;
CREATE TRIGGER invoices_immutable_trg BEFORE UPDATE OR DELETE ON public.invoices FOR EACH ROW EXECUTE FUNCTION public.guard_finalized_invoice();
DROP TRIGGER IF EXISTS invoice_lines_immutable_trg ON public.invoice_lines;
CREATE TRIGGER invoice_lines_immutable_trg BEFORE INSERT OR UPDATE OR DELETE ON public.invoice_lines FOR EACH ROW EXECUTE FUNCTION public.guard_finalized_invoice();

CREATE OR REPLACE FUNCTION public.guard_variant_stock_balance()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.quantity_on_hand <> 0 OR NEW.average_cost_paise <> 0 THEN
      RAISE EXCEPTION 'Create a variant at zero stock; use a recorded stock receipt or opening-stock adjustment.';
    END IF;
  ELSIF (NEW.quantity_on_hand IS DISTINCT FROM OLD.quantity_on_hand OR NEW.average_cost_paise IS DISTINCT FROM OLD.average_cost_paise)
     AND current_setting('isth.stock_write', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Stock and inventory cost can only change through audited inventory functions.';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS product_variants_stock_guard_trg ON public.product_variants;
CREATE TRIGGER product_variants_stock_guard_trg BEFORE INSERT OR UPDATE ON public.product_variants FOR EACH ROW EXECUTE FUNCTION public.guard_variant_stock_balance();

CREATE OR REPLACE FUNCTION public.record_business_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_old jsonb; v_new jsonb; v_id text;
BEGIN
  IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW); END IF;
  v_id := coalesce(v_new->>'id', v_old->>'id', v_new->>'user_id', v_old->>'user_id');
  INSERT INTO public.audit_logs(table_name, record_id, operation, actor_id, before_data, after_data)
  VALUES (TG_TABLE_NAME, coalesce(v_id, 'unknown'), TG_OP, auth.uid(), v_old, v_new);
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['products','product_variants','customers','suppliers','purchase_orders','expenses'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', t || '_audit_trg', t);
    EXECUTE format('CREATE TRIGGER %I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.record_business_audit()', t || '_audit_trg', t);
  END LOOP;
END $$;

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
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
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
    SELECT * INTO v_variant FROM public.product_variants WHERE id = (v_item->>'variant_id')::uuid AND is_active FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'A selected product variant is missing or inactive.'; END IF;
    v_qty := (v_item->>'quantity')::integer;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantity must be positive.'; END IF;
    IF v_variant.quantity_on_hand < v_qty THEN RAISE EXCEPTION 'Insufficient stock for variant %.', v_variant.name; END IF;
    v_price := CASE WHEN v_type = 'B2B' THEN v_variant.b2b_price_paise ELSE v_variant.d2c_price_paise END;
    IF v_price IS NULL THEN RAISE EXCEPTION 'A selling price is missing for variant %.', v_variant.name; END IF;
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
    v_price := CASE WHEN v_type = 'B2B' THEN v_variant.b2b_price_paise ELSE v_variant.d2c_price_paise END;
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
    SELECT v_invoice_id, p.id, v_variant.id, p.name || ' - ' || v_variant.name, v_variant.mrp_paise,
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
REVOKE ALL ON FUNCTION public.finalize_sale(jsonb, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.finalize_sale(jsonb, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.adjust_inventory(p_variant_id uuid, p_delta integer, p_reason text, p_movement_type text DEFAULT 'adjustment', p_unit_cost_paise bigint DEFAULT 0)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_variant public.product_variants%ROWTYPE; v_new integer; v_cost bigint;
BEGIN
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF p_delta = 0 OR nullif(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A non-zero adjustment and reason are required.'; END IF;
  IF p_unit_cost_paise < 0 THEN RAISE EXCEPTION 'Unit cost cannot be negative.'; END IF;
  IF p_movement_type NOT IN ('customer_return','supplier_return','damaged','expired','sample','giveaway','adjustment','opening_stock') THEN RAISE EXCEPTION 'Unsupported adjustment type.'; END IF;
  SELECT * INTO v_variant FROM public.product_variants WHERE id = p_variant_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Variant not found.'; END IF;
  v_new := v_variant.quantity_on_hand + p_delta;
  IF v_new < 0 THEN RAISE EXCEPTION 'Stock cannot become negative.'; END IF;
  v_cost := CASE WHEN p_delta > 0 AND p_unit_cost_paise > 0 THEN p_unit_cost_paise ELSE v_variant.average_cost_paise END;
  PERFORM set_config('isth.stock_write', 'on', true);
  UPDATE public.product_variants SET quantity_on_hand = v_new,
    average_cost_paise = CASE WHEN p_delta > 0 AND p_unit_cost_paise > 0 THEN round((v_variant.quantity_on_hand * v_variant.average_cost_paise + p_delta * p_unit_cost_paise)::numeric / v_new)::bigint ELSE average_cost_paise END,
    updated_at = now() WHERE id = p_variant_id;
  INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,unit_cost_paise,reason,actor_id)
  VALUES(p_variant_id,p_movement_type,p_delta,v_variant.quantity_on_hand,v_new,v_cost,p_reason,auth.uid());
  IF p_delta > 0 AND p_unit_cost_paise > 0 THEN
    INSERT INTO public.inventory_cost_layers(variant_id,quantity_received,quantity_remaining,unit_cost_paise)
    VALUES(p_variant_id,p_delta,p_delta,p_unit_cost_paise);
  END IF;
  RETURN v_new;
END;
$$;
REVOKE ALL ON FUNCTION public.adjust_inventory(uuid, integer, text, text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.adjust_inventory(uuid, integer, text, text, bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.receive_purchase_line(p_purchase_line_id uuid, p_quantity integer)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
DECLARE v_line public.purchase_order_lines%ROWTYPE; v_variant public.product_variants%ROWTYPE; v_new_qty integer; v_cost bigint;
BEGIN
  IF NOT public.is_workspace_admin() THEN RAISE EXCEPTION 'Not authorized for this workspace.'; END IF;
  IF p_quantity <= 0 THEN RAISE EXCEPTION 'Received quantity must be positive.'; END IF;
  SELECT * INTO v_line FROM public.purchase_order_lines WHERE id = p_purchase_line_id FOR UPDATE;
  IF NOT FOUND OR v_line.quantity_received + p_quantity > v_line.quantity_ordered THEN RAISE EXCEPTION 'Received quantity exceeds remaining purchase quantity.'; END IF;
  SELECT * INTO v_variant FROM public.product_variants WHERE id = v_line.variant_id FOR UPDATE;
  v_cost := v_line.unit_cost_paise + v_line.additional_unit_cost_paise;
  v_new_qty := v_variant.quantity_on_hand + p_quantity;
  PERFORM set_config('isth.stock_write', 'on', true);
  UPDATE public.product_variants SET average_cost_paise = CASE WHEN v_new_qty = 0 THEN v_cost ELSE round((quantity_on_hand * average_cost_paise + p_quantity * v_cost)::numeric / v_new_qty)::bigint END,
    quantity_on_hand = v_new_qty, updated_at = now() WHERE id = v_variant.id;
  UPDATE public.purchase_order_lines SET quantity_received = quantity_received + p_quantity WHERE id = p_purchase_line_id;
  INSERT INTO public.inventory_cost_layers(variant_id,purchase_order_line_id,quantity_received,quantity_remaining,unit_cost_paise)
  VALUES(v_variant.id,p_purchase_line_id,p_quantity,p_quantity,v_cost);
  INSERT INTO public.stock_movements(variant_id,movement_type,quantity_delta,previous_quantity,updated_quantity,unit_cost_paise,reference_type,reference_id,actor_id)
  VALUES(v_variant.id,'purchase_received',p_quantity,v_variant.quantity_on_hand,v_new_qty,v_cost,'purchase_order_line',p_purchase_line_id,auth.uid());
  UPDATE public.purchase_orders po SET status = CASE WHEN EXISTS (SELECT 1 FROM public.purchase_order_lines l WHERE l.purchase_order_id=po.id AND l.quantity_received < l.quantity_ordered) THEN 'part_received' ELSE 'received' END, updated_at=now()
  WHERE po.id = v_line.purchase_order_id;
  RETURN v_new_qty;
END;
$$;
REVOKE ALL ON FUNCTION public.receive_purchase_line(uuid, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.receive_purchase_line(uuid, integer) TO authenticated;

COMMENT ON TABLE public.product_variants IS 'Variant-level prices, stock balances and weighted-average cost. Monetary values are integer INR paise.';
COMMENT ON TABLE public.stock_movements IS 'Append-only stock ledger; every stock adjustment and sale is linked to a recorded movement.';
COMMENT ON FUNCTION public.finalize_sale(jsonb, uuid) IS 'Atomically validates stock, snapshots prices/costs, allocates discounts, records payment, and finalizes an invoice.';
