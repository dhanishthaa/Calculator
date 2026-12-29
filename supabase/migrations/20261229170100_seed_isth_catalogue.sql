-- Idempotent catalogue import from the price table in the user-provided checklist.
-- Existing product IDs, stock balances, SKU values, and invoice snapshots are preserved.
-- Any existing MRP or SKU conflict aborts the migration instead of silently overwriting it.

CREATE TEMP TABLE isth_catalogue_seed (
  product_name text NOT NULL,
  match_name text NOT NULL,
  collection_name text NOT NULL,
  product_category text NOT NULL,
  old_mrp numeric(12,2),
  mrp_50 numeric(12,2),
  mrp_6 numeric(12,2),
  mrp_10 numeric(12,2)
) ON COMMIT DROP;

INSERT INTO isth_catalogue_seed(product_name,match_name,collection_name,product_category,old_mrp,mrp_50,mrp_6,mrp_10) VALUES
  ('Kawaii Marshmallow','Kawaii Marshmallow','OLD 10 COLLECTION','PERFUME',1699,NULL,NULL,NULL),
  ('First Love','First Love','OLD 10 COLLECTION','PERFUME',1299,NULL,NULL,NULL),
  ('Cashmere Oud','Cashmere Oud','OLD 10 COLLECTION','PERFUME',1699,NULL,NULL,NULL),
  ('Orion','Orion','OLD 10 COLLECTION','PERFUME',1299,NULL,NULL,NULL),
  ('The Ocean''s','The Ocean','OLD 10 COLLECTION','PERFUME',1499,NULL,NULL,NULL),
  ('Velvet Night','Velvet Night','OLD 10 COLLECTION','PERFUME',1399,NULL,NULL,NULL),
  ('Imperial','Imperial','OLD 10 COLLECTION','PERFUME',1299,NULL,NULL,NULL),
  ('Northern Star','Northern Star','OLD 10 COLLECTION','PERFUME',1299,NULL,NULL,NULL),
  ('Fiery Soul','Fiery Soul','OLD 10 COLLECTION','PERFUME',1799,NULL,NULL,NULL),
  ('Sweet Seduction','Sweet Seduction','OLD 10 COLLECTION','PERFUME',NULL,NULL,NULL,NULL),
  ('Vampire Blood','Vampire Blood','NEW 26 COLLECTION','PERFUME',NULL,1332,750,1250),
  ('Hawas For Him','Hawas For Him','NEW 26 COLLECTION','PERFUME',NULL,1498,417,583),
  ('Hawas Ice','Hawas Ice','NEW 26 COLLECTION','PERFUME',NULL,1498,417,583),
  ('Ultra Male','Ultra Male','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Musk Berry','Musk Berry','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Le Male Elixir','Le Male Elixir','NEW 26 COLLECTION','PERFUME',NULL,1498,750,1250),
  ('Opium Green','Opium Green','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Club Intense','Club Intense','NEW 26 COLLECTION','PERFUME',NULL,1498,750,1250),
  ('Yara Lattafa','Yara Lattafa','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Rose Oud','Rose Oud','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Narciso For Her','Narciso For Her','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Gucci Flora','Gucci Flora','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('PDM Delina','PDM Delina','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Burberry Weekend','Burberry Weekend','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Armani Code','Armani Code','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Stronger Amber','Stronger Amber','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Kenzo Flower','Kenzo Flower','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Red Tobacco','Red Tobacco','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Gold Intense Oud','Gold Intense Oud','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Wicked Secret','Wicked Secret','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('CK One','CK One','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Fahrenheit','Fahrenheit','NEW 26 COLLECTION','PERFUME',NULL,1332,417,583),
  ('Reef Crystal','Reef Crystal','NEW 26 COLLECTION','PERFUME',NULL,1332,750,1250),
  ('Ruh Khus','Ruh Khus','NEW 26 COLLECTION','PERFUME',NULL,1332,750,1250),
  ('Bakhoor','Bakhoor','NEW 26 COLLECTION','PERFUME',NULL,1332,750,1250),
  ('Hawaii Musk','Hawaii Musk','NEW 26 COLLECTION','PERFUME',NULL,1332,750,1250);

DO $$
DECLARE v_conflicts text;
BEGIN
  SELECT string_agg(format('%s: database ₹%s, checklist ₹%s',p.name,p.mrp_paise::numeric/100,
    coalesce(s.old_mrp,s.mrp_50)), '; ')
  INTO v_conflicts
  FROM isth_catalogue_seed s JOIN public.products p ON lower(p.name)=lower(s.match_name)
  WHERE coalesce(s.old_mrp,s.mrp_50) IS NOT NULL AND p.mrp_paise IS NOT NULL
    AND p.mrp_paise<>round(coalesce(s.old_mrp,s.mrp_50)*100)::bigint;
  IF v_conflicts IS NOT NULL THEN RAISE EXCEPTION 'Catalogue import price conflicts require owner review: %',v_conflicts; END IF;

  SELECT string_agg(s.product_name, ', ') INTO v_conflicts
  FROM isth_catalogue_seed s JOIN public.products p ON lower(p.name)=lower(s.match_name)
  GROUP BY s.product_name HAVING count(*)>1;
  IF v_conflicts IS NOT NULL THEN RAISE EXCEPTION 'Duplicate existing product names require review: %',v_conflicts; END IF;

  SELECT string_agg(s.product_name, ', ') INTO v_conflicts
  FROM isth_catalogue_seed s JOIN public.products p ON lower(p.name)=lower(s.product_name)
  WHERE lower(s.product_name)<>lower(s.match_name)
    AND lower(p.name)<>lower(s.match_name);
  IF v_conflicts IS NOT NULL THEN RAISE EXCEPTION 'Product-name alias collides with another existing product: %',v_conflicts; END IF;

  IF EXISTS (
    SELECT 1 FROM isth_catalogue_seed s
    JOIN public.products p ON lower(p.name)=lower(s.match_name)
    JOIN public.product_variants v ON v.product_id=p.id
    CROSS JOIN LATERAL (VALUES
      ('Size not specified',NULL::numeric,s.old_mrp,'PERFUME'::text),
      ('50 ml',50::numeric,s.mrp_50,'PERFUME'::text),
      ('6 ml',6::numeric,s.mrp_6,'ML'::text),
      ('10 ml',10::numeric,s.mrp_10,'ML'::text)
    ) AS x(variant_name,size_ml,price,category)
    WHERE x.price IS NOT NULL AND lower(v.name)=lower(x.variant_name)
      AND v.original_mrp IS NOT NULL AND v.original_mrp<>x.price
  ) THEN RAISE EXCEPTION 'Existing variant original MRP conflicts with the source list; no catalogue rows were changed.'; END IF;

  IF EXISTS (
    SELECT 1 FROM isth_catalogue_seed s
    CROSS JOIN LATERAL (VALUES
      ('Size not specified',s.old_mrp,'PERFUME'::text),
      ('50 ml',s.mrp_50,'PERFUME'::text),
      ('6 ml',s.mrp_6,'ML'::text),
      ('10 ml',s.mrp_10,'ML'::text)
    ) AS x(variant_name,price,category)
    JOIN public.product_variants v ON v.sku = 'ISTH-' || CASE WHEN s.collection_name='OLD 10 COLLECTION' THEN 'OLD10' ELSE 'NEW26' END || '-' ||
      regexp_replace(upper(s.product_name),'[^A-Z0-9]+','-','g') || '-' ||
      CASE WHEN x.variant_name='Size not specified' THEN 'SIZE-UNSPECIFIED'
        ELSE regexp_replace(regexp_replace(upper(x.variant_name),'[^A-Z0-9]+','-','g'),'-ML$','ML') END
    JOIN public.products p ON p.id=v.product_id
    WHERE lower(p.name)<>lower(s.match_name) OR lower(v.name)<>lower(x.variant_name)
  ) THEN RAISE EXCEPTION 'A generated catalogue SKU is already assigned to a different record.'; END IF;
END $$;

-- Keep all pre-existing product IDs and only normalize the confirmed The Ocean alias.
INSERT INTO public.products(name,category,collection_name,mrp_paise,active)
SELECT s.product_name,s.product_category,s.collection_name,
  CASE WHEN coalesce(s.old_mrp,s.mrp_50) IS NULL THEN NULL ELSE round(coalesce(s.old_mrp,s.mrp_50)*100)::bigint END,true
FROM isth_catalogue_seed s
WHERE NOT EXISTS (SELECT 1 FROM public.products p WHERE lower(p.name)=lower(s.match_name) AND p.archived_at IS NULL)
  AND NOT EXISTS (SELECT 1 FROM public.products p WHERE lower(p.name)=lower(s.product_name) AND p.archived_at IS NULL)
LIMIT 100;

UPDATE public.products p SET name=s.product_name,category=s.product_category,collection_name=s.collection_name,
  mrp_paise=coalesce(p.mrp_paise,CASE WHEN coalesce(s.old_mrp,s.mrp_50) IS NULL THEN NULL ELSE round(coalesce(s.old_mrp,s.mrp_50)*100)::bigint END),
  updated_at=now()
FROM isth_catalogue_seed s
WHERE lower(p.name)=lower(s.match_name) AND p.archived_at IS NULL;

CREATE TEMP TABLE isth_catalogue_variants ON COMMIT DROP AS
SELECT s.product_name,s.match_name,s.collection_name,s.product_category,x.variant_name,x.size_ml,x.price,x.category,
  'ISTH-' || CASE WHEN s.collection_name='OLD 10 COLLECTION' THEN 'OLD10' ELSE 'NEW26' END || '-' ||
    regexp_replace(upper(s.product_name),'[^A-Z0-9]+','-','g') || '-' ||
    CASE WHEN x.variant_name='Size not specified' THEN 'SIZE-UNSPECIFIED'
      ELSE regexp_replace(regexp_replace(upper(x.variant_name),'[^A-Z0-9]+','-','g'),'-ML$','ML') END AS sku
FROM isth_catalogue_seed s
CROSS JOIN LATERAL (VALUES
  ('Size not specified',NULL::numeric,s.old_mrp,'PERFUME'::text),
  ('50 ml',50::numeric,s.mrp_50,'PERFUME'::text),
  ('6 ml',6::numeric,s.mrp_6,'ML'::text),
  ('10 ml',10::numeric,s.mrp_10,'ML'::text)
) AS x(variant_name,size_ml,price,category)
WHERE (s.collection_name='OLD 10 COLLECTION' AND x.variant_name='Size not specified')
   OR (s.collection_name='NEW 26 COLLECTION' AND x.variant_name<>'Size not specified');

INSERT INTO public.product_variants(product_id,name,category,size_ml,original_mrp,sku,quantity_on_hand,reorder_level,is_active)
SELECT p.id,v.variant_name,v.category,v.size_ml,v.price,v.sku,0,0,true
FROM isth_catalogue_variants v
JOIN public.products p ON lower(p.name)=lower(v.product_name) AND p.archived_at IS NULL
WHERE NOT EXISTS (SELECT 1 FROM public.product_variants existing
  WHERE existing.product_id=p.id AND lower(existing.name)=lower(v.variant_name))
LIMIT 100
ON CONFLICT (product_id,name) DO NOTHING;

DO $$
DECLARE v_products integer; v_variants integer; v_missing_prices integer; v_categories integer;
BEGIN
  SELECT count(*) INTO v_products FROM public.products WHERE collection_name IN ('OLD 10 COLLECTION','NEW 26 COLLECTION');
  SELECT count(*) INTO v_variants FROM public.product_variants v JOIN public.products p ON p.id=v.product_id
    WHERE p.collection_name IN ('OLD 10 COLLECTION','NEW 26 COLLECTION');
  SELECT count(*) INTO v_missing_prices FROM public.product_variants v JOIN public.products p ON p.id=v.product_id
    WHERE p.collection_name='OLD 10 COLLECTION' AND p.name='Sweet Seduction' AND v.original_mrp IS NULL;
  SELECT count(*) INTO v_categories FROM public.custom_categories WHERE category_type='product' AND name IN ('PERFUME','ML','OIL') AND is_active;
  IF v_products<>36 OR v_variants<>88 OR v_missing_prices<>1 OR v_categories<>3 THEN
    RAISE EXCEPTION 'Catalogue import validation failed: products %, variants %, unpriced Sweet Seduction %, active categories %.',
      v_products,v_variants,v_missing_prices,v_categories;
  END IF;
END $$;
