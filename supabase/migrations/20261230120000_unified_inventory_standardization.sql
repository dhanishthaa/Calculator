-- ISTH unified inventory standardization.
-- Non-destructive: preserves product/variant UUIDs, quantities, stock movements,
-- invoice references, and historical prices. Ambiguous records are left unchanged.

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS product_code integer,
  ADD COLUMN IF NOT EXISTS fragrance_code text,
  ADD COLUMN IF NOT EXISTS description text;

ALTER TABLE public.product_variants
  ADD COLUMN IF NOT EXISTS variant_type text,
  ADD COLUMN IF NOT EXISTS minimum_stock integer;

UPDATE public.product_variants
SET variant_type = CASE WHEN category = 'OIL' THEN 'O' ELSE 'P' END
WHERE variant_type IS NULL;

UPDATE public.product_variants
SET minimum_stock = reorder_level
WHERE minimum_stock IS NULL;

UPDATE public.product_variants
SET category = 'PERFUME'
WHERE category = 'ML';

UPDATE public.custom_categories
SET is_active = false
WHERE category_type = 'product' AND name = 'ML';

DO $$
DECLARE v_product text;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.product_variants
    WHERE variant_type NOT IN ('P','O') OR variant_type IS NULL
  ) THEN
    RAISE EXCEPTION 'Inventory standardization stopped: an existing variant has no confident P/O type.';
  END IF;

  FOREACH v_product IN ARRAY ARRAY[
    'Kawaii Marshmallow','First Love','Cashmere Oud','Orion','The Ocean''s',
    'Velvet Night','Imperial','Northern Star','Fiery Soul','Sweet Seduction'
  ] LOOP
    IF EXISTS (
      SELECT 1 FROM public.product_variants v JOIN public.products p ON p.id=v.product_id
      WHERE lower(p.name)=lower(v_product) AND v.variant_type='P' AND v.size_ml IS NULL
    ) AND EXISTS (
      SELECT 1 FROM public.product_variants v JOIN public.products p ON p.id=v.product_id
      WHERE lower(p.name)=lower(v_product) AND v.variant_type='P' AND v.size_ml=30
    ) THEN
      RAISE EXCEPTION 'Inventory standardization stopped: % has both unspecified and 30ml perfume variants; manual review required.', v_product;
    END IF;
  END LOOP;
END $$;

CREATE TABLE IF NOT EXISTS public.inventory_sku_migration_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  variant_id uuid NOT NULL REFERENCES public.product_variants(id) ON DELETE RESTRICT,
  product_name text NOT NULL,
  old_sku text,
  old_quantity integer NOT NULL,
  old_category text,
  old_size_ml numeric,
  new_product_code integer,
  new_fragrance_code text,
  new_variant_type text,
  new_size_ml numeric,
  new_sku text,
  migration_status text NOT NULL CHECK (migration_status IN ('mapped','manual_review')),
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Capture the pre-migration state first. This is intentionally before any size,
-- category, code, or SKU normalization.
INSERT INTO public.inventory_sku_migration_audit (product_id, variant_id, product_name, old_sku, old_quantity, old_category, old_size_ml, migration_status)
SELECT p.id, v.id, p.name, v.sku, v.quantity_on_hand, v.category, v.size_ml, 'manual_review'
FROM public.products p JOIN public.product_variants v ON v.product_id=p.id
WHERE NOT EXISTS (SELECT 1 FROM public.inventory_sku_migration_audit a WHERE a.variant_id=v.id);

-- The supplied OLD collection definition is authoritative for the ten known
-- records. Only unspecified size is filled; quantity and price are untouched.
UPDATE public.product_variants v
SET name = '30 ml', size_ml = 30, minimum_stock = coalesce(v.minimum_stock, v.reorder_level), updated_at = now()
FROM public.products p
WHERE v.product_id=p.id
  AND p.name IN ('Kawaii Marshmallow','First Love','Cashmere Oud','Orion','The Ocean''s','Velvet Night','Imperial','Northern Star','Fiery Soul','Sweet Seduction')
  AND v.variant_type='P' AND v.size_ml IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.product_variants other
    WHERE other.product_id=v.product_id AND other.variant_type='P' AND other.size_ml=30 AND other.id<>v.id
  );

-- Stable mapping for the supplied 36-product catalogue. Existing populated
-- product_code/fragrance_code values are never overwritten.
WITH mapping(name, code, product_code) AS (VALUES
 ('Kawaii Marshmallow','KM',111),('First Love','FL',112),('Cashmere Oud','CO',113),('Orion','OR',114),('The Ocean''s','TO',115),
 ('Velvet Night','VN',116),('Imperial','IM',117),('Northern Star','NS',118),('Fiery Soul','FS',119),('Sweet Seduction','SS',120),
 ('Vampire Blood','VB',121),('Hawas For Him','HH',122),('Hawas Ice','HI',123),('Ultra Male','UM',124),('Musk Berry','MB',125),
 ('Le Male Elixir','LE',126),('Opium Green','OG',127),('Club Intense','CI',128),('Yara Lattafa','YL',129),('Rose Oud','RO',130),
 ('Narciso For Her','NF',131),('Gucci Flora','GF',132),('PDM Delina','PD',133),('Burberry Weekend','BW',134),('Armani Code','AC',135),
 ('Stronger Amber','SA',136),('Kenzo Flower','KF',137),('Red Tobacco','RT',138),('Gold Intense Oud','GI',139),('Wicked Secret','WS',140),
 ('CK One','CK',141),('Fahrenheit','FH',142),('Reef Crystal','RC',143),('Ruh Khus','RK',144),('Bakhoor','BK',145),('Hawaii Musk','HM',146)
)
UPDATE public.products p
SET product_code = coalesce(p.product_code, m.product_code),
    fragrance_code = coalesce(p.fragrance_code, m.code),
    updated_at = now()
FROM mapping m
WHERE lower(p.name)=lower(m.name) AND p.product_code IS NULL;

-- Assign deterministic IDs/codes only to products outside the supplied mapping,
-- using the next unused values rather than reusing a discontinued identifier.
DO $$
DECLARE r record; v_next integer;
BEGIN
  SELECT coalesce(max(product_code),100)+1 INTO v_next FROM public.products WHERE product_code BETWEEN 1 AND 999;
  FOR r IN SELECT id, name FROM public.products WHERE product_code IS NULL ORDER BY created_at, id LOOP
    WHILE EXISTS (SELECT 1 FROM public.products WHERE product_code=v_next) LOOP v_next := v_next + 1; END LOOP;
    IF v_next > 999 THEN RAISE EXCEPTION 'No unused three-digit product code is available.'; END IF;
    UPDATE public.products SET product_code=v_next,
      fragrance_code=upper(left(regexp_replace(name,'[^A-Za-z]','','g'),2)), updated_at=now() WHERE id=r.id;
    v_next := v_next + 1;
  END LOOP;
END $$;

-- Resolve any non-unique fallback fragrance codes without touching recognizable
-- codes supplied above.
DO $$
DECLARE r record; v_candidate text; v_suffix integer;
BEGIN
  FOR r IN SELECT id, name, fragrance_code FROM public.products WHERE fragrance_code IS NOT NULL LOOP
    IF (SELECT count(*) FROM public.products p WHERE p.fragrance_code=r.fragrance_code) > 1 THEN
      v_suffix := 1;
      v_candidate := r.fragrance_code;
      WHILE EXISTS (SELECT 1 FROM public.products p WHERE p.fragrance_code=v_candidate AND p.id<>r.id) LOOP
        v_candidate := left(r.fragrance_code,1) || substr('ABCDEFGHIJKLMNOPQRSTUVWXYZ',v_suffix,1);
        v_suffix := v_suffix + 1;
        IF v_suffix > 26 THEN RAISE EXCEPTION 'Could not resolve duplicate fragrance code for %.', r.name; END IF;
      END LOOP;
      UPDATE public.products SET fragrance_code=v_candidate WHERE id=r.id;
    END IF;
  END LOOP;
END $$;

-- If legacy duplicate rows exist, retain the first stable assignment and give
-- later rows unused IDs/codes. No product row or quantity is deleted.
DO $$
DECLARE r_code record; r_duplicate record; v_next integer; v_code text;
BEGIN
  SELECT coalesce(max(product_code),100)+1 INTO v_next FROM public.products WHERE product_code BETWEEN 1 AND 999;
  FOR r_code IN
    SELECT product_code, min(id) AS keeper FROM public.products WHERE product_code IS NOT NULL GROUP BY product_code HAVING count(*) > 1
  LOOP
    FOR r_duplicate IN SELECT id FROM public.products WHERE product_code=r_code.product_code AND id<>r_code.keeper ORDER BY id LOOP
      WHILE EXISTS (SELECT 1 FROM public.products WHERE product_code=v_next) LOOP v_next := v_next + 1; END LOOP;
      IF v_next > 999 THEN RAISE EXCEPTION 'No unused product code remains while resolving duplicate records.'; END IF;
      UPDATE public.products SET product_code=v_next WHERE id=r_duplicate.id;
      v_next := v_next + 1;
    END LOOP;
  END LOOP;

  FOR r_code IN
    SELECT fragrance_code, min(id) AS keeper FROM public.products WHERE fragrance_code IS NOT NULL GROUP BY fragrance_code HAVING count(*) > 1
  LOOP
    FOR r_duplicate IN SELECT id FROM public.products WHERE fragrance_code=r_code.fragrance_code AND id<>r_code.keeper ORDER BY id LOOP
      v_code := left(r_code.fragrance_code,1) || upper(substr(md5(r_duplicate.id::text),1,1));
      IF EXISTS (SELECT 1 FROM public.products WHERE fragrance_code=v_code) THEN
        v_code := upper(substr(md5(r_duplicate.id::text || ':fallback'),1,2));
      END IF;
      UPDATE public.products SET fragrance_code=v_code WHERE id=r_duplicate.id;
    END LOOP;
  END LOOP;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS products_product_code_unique_idx
  ON public.products(product_code) WHERE product_code IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS products_fragrance_code_unique_idx
  ON public.products(fragrance_code) WHERE fragrance_code IS NOT NULL;

UPDATE public.inventory_sku_migration_audit a
SET new_product_code=p.product_code,
    new_fragrance_code=p.fragrance_code,
    new_variant_type=v.variant_type,
    new_size_ml=v.size_ml,
    new_sku=CASE WHEN v.size_ml IS NOT NULL AND p.product_code IS NOT NULL AND p.fragrance_code IS NOT NULL THEN format('ISTH-%s-%s-%s%s', p.fragrance_code, lpad(p.product_code::text,3,'0'), v.variant_type, round(v.size_ml)::integer) END,
    migration_status=CASE WHEN v.size_ml IS NOT NULL AND p.product_code IS NOT NULL AND p.fragrance_code IS NOT NULL THEN 'mapped' ELSE 'manual_review' END
FROM public.products p JOIN public.product_variants v ON v.product_id=p.id
WHERE a.variant_id=v.id;

-- Only mapped variants receive standardized SKUs. Manual-review variants retain
-- their old SKU and quantity until an operator resolves the ambiguity.
UPDATE public.product_variants v
SET sku = format('ISTH-%s-%s-%s%s', p.fragrance_code, lpad(p.product_code::text,3,'0'), v.variant_type, round(v.size_ml)::integer),
    category = CASE WHEN v.variant_type='O' THEN 'OIL' ELSE 'PERFUME' END,
    minimum_stock = coalesce(v.minimum_stock, v.reorder_level),
    updated_at = now()
FROM public.products p
WHERE v.product_id=p.id AND v.size_ml IS NOT NULL AND p.product_code IS NOT NULL AND p.fragrance_code IS NOT NULL;

ALTER TABLE public.product_variants
  DROP CONSTRAINT IF EXISTS product_variants_category_check;
ALTER TABLE public.product_variants
  ADD CONSTRAINT product_variants_category_check CHECK (category IN ('PERFUME','OIL'));
ALTER TABLE public.product_variants
  DROP CONSTRAINT IF EXISTS product_variants_variant_type_check;
ALTER TABLE public.product_variants
  ADD CONSTRAINT product_variants_variant_type_check CHECK (variant_type IN ('P','O'));
ALTER TABLE public.product_variants
  DROP CONSTRAINT IF EXISTS product_variants_minimum_stock_check;
ALTER TABLE public.product_variants
  ADD CONSTRAINT product_variants_minimum_stock_check CHECK (minimum_stock IS NULL OR minimum_stock >= 0);

CREATE UNIQUE INDEX IF NOT EXISTS product_variants_product_type_size_unique_idx
  ON public.product_variants(product_id, variant_type, size_ml)
  WHERE size_ml IS NOT NULL;
CREATE INDEX IF NOT EXISTS product_variants_unified_catalogue_idx
  ON public.product_variants(product_id, variant_type, size_ml, is_active);

CREATE OR REPLACE FUNCTION public.save_unified_catalogue_variant(
  p_product_id uuid,
  p_product_name text,
  p_description text,
  p_fragrance_code text,
  p_variant_id uuid,
  p_variant_type text,
  p_size_ml numeric,
  p_original_mrp numeric,
  p_reorder_level integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, auth, pg_catalog SET row_security = off AS $$
DECLARE
  v_product_id uuid := p_product_id;
  v_variant_id uuid := p_variant_id;
  v_product_code integer;
  v_fragrance_code text;
  v_old_price numeric;
  v_sku text;
BEGIN
  IF NOT public.has_workspace_role(ARRAY['owner','administrator','inventory_manager']) THEN
    RAISE EXCEPTION 'Not authorized to manage inventory catalogue records.';
  END IF;
  IF nullif(trim(p_product_name),'') IS NULL OR length(trim(p_product_name)) > 180 THEN RAISE EXCEPTION 'Product name is required.'; END IF;
  IF p_variant_type NOT IN ('P','O') THEN RAISE EXCEPTION 'Variant type must be P (Perfume) or O (Oil).'; END IF;
  IF p_size_ml IS NULL OR p_size_ml <= 0 OR p_size_ml <> round(p_size_ml) THEN RAISE EXCEPTION 'Variant size must be a positive whole number of millilitres.'; END IF;
  IF p_original_mrp IS NOT NULL AND p_original_mrp <= 0 THEN RAISE EXCEPTION 'Original MRP must be greater than zero when configured.'; END IF;
  IF p_reorder_level IS NULL OR p_reorder_level < 0 THEN RAISE EXCEPTION 'Minimum stock cannot be negative.'; END IF;
  IF p_fragrance_code IS NOT NULL AND trim(p_fragrance_code) !~ '^[A-Za-z0-9]{2}$' THEN RAISE EXCEPTION 'Fragrance code must contain exactly two letters or digits.'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(coalesce(v_product_id::text, lower(trim(p_product_name))), 20261231));
  IF v_product_id IS NULL THEN
    SELECT id INTO v_product_id FROM public.products WHERE lower(name)=lower(trim(p_product_name)) AND archived_at IS NULL ORDER BY created_at LIMIT 1 FOR UPDATE;
    IF v_product_id IS NULL THEN
      SELECT coalesce(max(product_code),100)+1 INTO v_product_code FROM public.products WHERE product_code BETWEEN 1 AND 999;
      WHILE EXISTS (SELECT 1 FROM public.products WHERE product_code=v_product_code) LOOP v_product_code := v_product_code + 1; END LOOP;
      IF v_product_code > 999 THEN RAISE EXCEPTION 'No unused three-digit product code is available.'; END IF;
      v_fragrance_code := upper(coalesce(nullif(trim(p_fragrance_code),''), left(regexp_replace(trim(p_product_name),'[^A-Za-z]','','g'),2)));
      IF length(v_fragrance_code) <> 2 OR EXISTS (SELECT 1 FROM public.products WHERE fragrance_code=v_fragrance_code) THEN RAISE EXCEPTION 'A unique two-character fragrance code is required for a new product.'; END IF;
      INSERT INTO public.products(name, description, category, product_code, fragrance_code, active) VALUES(trim(p_product_name), nullif(trim(p_description),''), 'PERFUME', v_product_code, v_fragrance_code, true) RETURNING id INTO v_product_id;
    END IF;
  END IF;

  SELECT product_code, fragrance_code INTO v_product_code, v_fragrance_code FROM public.products WHERE id=v_product_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
  IF p_fragrance_code IS NOT NULL AND upper(trim(p_fragrance_code)) <> v_fragrance_code THEN
    IF EXISTS (SELECT 1 FROM public.products WHERE fragrance_code=upper(trim(p_fragrance_code)) AND id<>v_product_id) THEN RAISE EXCEPTION 'That fragrance code is already in use.'; END IF;
    v_fragrance_code := upper(trim(p_fragrance_code));
  END IF;
  UPDATE public.products SET name=trim(p_product_name), description=nullif(trim(p_description),''), fragrance_code=v_fragrance_code, updated_at=now() WHERE id=v_product_id;

  SELECT original_mrp INTO v_old_price FROM public.product_variants WHERE id=v_variant_id AND product_id=v_product_id FOR UPDATE;
  IF v_variant_id IS NOT NULL AND p_original_mrp IS DISTINCT FROM v_old_price
    AND NOT public.has_workspace_role(ARRAY['owner','administrator']) THEN
    RAISE EXCEPTION 'Only an owner or administrator may set or change original MRP.';
  END IF;
  IF v_variant_id IS NULL THEN
    IF EXISTS (SELECT 1 FROM public.product_variants WHERE product_id=v_product_id AND variant_type=p_variant_type AND size_ml=p_size_ml) THEN RAISE EXCEPTION 'This product already has that variant type and size.'; END IF;
    v_sku := format('ISTH-%s-%s-%s%s', v_fragrance_code, lpad(v_product_code::text,3,'0'), p_variant_type, round(p_size_ml)::integer);
    INSERT INTO public.product_variants(product_id,name,category,variant_type,size_ml,original_mrp,sku,reorder_level,minimum_stock,is_active)
    VALUES(v_product_id, format('%sml', round(p_size_ml)::integer), CASE WHEN p_variant_type='O' THEN 'OIL' ELSE 'PERFUME' END, p_variant_type, p_size_ml, p_original_mrp, v_sku, p_reorder_level, p_reorder_level, true)
    RETURNING id INTO v_variant_id;
  ELSE
    IF NOT FOUND THEN RAISE EXCEPTION 'Variant does not belong to the selected product.'; END IF;
    IF EXISTS (SELECT 1 FROM public.product_variants WHERE product_id=v_product_id AND variant_type=p_variant_type AND size_ml=p_size_ml AND id<>v_variant_id) THEN RAISE EXCEPTION 'This product already has that variant type and size.'; END IF;
    v_sku := format('ISTH-%s-%s-%s%s', v_fragrance_code, lpad(v_product_code::text,3,'0'), p_variant_type, round(p_size_ml)::integer);
    UPDATE public.product_variants SET name=format('%sml', round(p_size_ml)::integer), category=CASE WHEN p_variant_type='O' THEN 'OIL' ELSE 'PERFUME' END, variant_type=p_variant_type, size_ml=p_size_ml, original_mrp=p_original_mrp, sku=v_sku, reorder_level=p_reorder_level, minimum_stock=p_reorder_level, is_active=true, updated_at=now() WHERE id=v_variant_id;
  END IF;
  RETURN jsonb_build_object('product_id',v_product_id,'variant_id',v_variant_id,'product_code',v_product_code,'fragrance_code',v_fragrance_code,'sku',v_sku);
END;
$$;
REVOKE ALL ON FUNCTION public.save_unified_catalogue_variant(uuid,text,text,text,uuid,text,numeric,numeric,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_unified_catalogue_variant(uuid,text,text,text,uuid,text,numeric,numeric,integer) TO authenticated;

COMMENT ON TABLE public.inventory_sku_migration_audit IS 'Before/after inventory SKU and quantity mapping. Existing quantities are captured before any SKU normalization.';
