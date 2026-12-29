-- Explicitly remove inherited/default view visibility from unauthenticated roles.
REVOKE ALL ON TABLE public.invoice_register FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.invoice_register TO authenticated;
