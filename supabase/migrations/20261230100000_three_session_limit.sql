-- ISTH: backend-enforced maximum of three independent Supabase Auth sessions.
-- Additive only: no auth users, business data, or refresh-token settings are changed.

CREATE TABLE IF NOT EXISTS public.user_active_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  session_identifier uuid NOT NULL,
  device_identifier text,
  device_name text,
  browser_name text,
  operating_system text,
  ip_address inet,
  location_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  last_active_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '30 days'),
  revoked_at timestamptz,
  session_status text NOT NULL DEFAULT 'active' CHECK (session_status IN ('active', 'expired', 'revoked')),
  UNIQUE (user_id, session_identifier)
);

CREATE INDEX IF NOT EXISTS user_active_sessions_user_status_idx
  ON public.user_active_sessions (user_id, session_status, expires_at);
CREATE INDEX IF NOT EXISTS user_active_sessions_last_active_idx
  ON public.user_active_sessions (user_id, last_active_at DESC);

ALTER TABLE public.user_active_sessions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS user_active_sessions_select_own ON public.user_active_sessions;
CREATE POLICY user_active_sessions_select_own
  ON public.user_active_sessions FOR SELECT TO authenticated
  USING (user_id = auth.uid());

REVOKE ALL ON TABLE public.user_active_sessions FROM anon, authenticated;
GRANT SELECT ON TABLE public.user_active_sessions TO authenticated;

CREATE OR REPLACE FUNCTION public.current_auth_session_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth AS $$
  SELECT NULLIF(auth.jwt() ->> 'session_id', '')::uuid;
$$;

CREATE OR REPLACE FUNCTION public.session_ip_address()
RETURNS inet
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth AS $$
DECLARE
  v_headers jsonb;
  v_ip text;
BEGIN
  BEGIN
    v_headers := current_setting('request.headers', true)::jsonb;
  EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
  END;
  v_ip := split_part(coalesce(v_headers ->> 'x-forwarded-for', v_headers ->> 'x-real-ip', ''), ',', 1);
  RETURN NULLIF(trim(v_ip), '')::inet;
EXCEPTION WHEN OTHERS THEN
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.is_current_session_active()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
  SELECT auth.uid() IS NOT NULL
    AND public.current_auth_session_id() IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.user_active_sessions s
      WHERE s.user_id = auth.uid()
        AND s.session_identifier = public.current_auth_session_id()
        AND s.session_status = 'active'
        AND s.revoked_at IS NULL
        AND s.expires_at > now()
    );
$$;

CREATE OR REPLACE FUNCTION public.register_my_session(
  p_device_identifier text DEFAULT NULL,
  p_device_name text DEFAULT NULL,
  p_browser_name text DEFAULT NULL,
  p_operating_system text DEFAULT NULL,
  p_location_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS public.user_active_sessions
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog SET row_security = off AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_session_id uuid := public.current_auth_session_id();
  v_existing public.user_active_sessions;
  v_active_count integer;
  v_result public.user_active_sessions;
BEGIN
  IF v_user_id IS NULL OR v_session_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated Supabase session is required.' USING ERRCODE = '42501';
  END IF;

  -- Serialize all registrations for one Auth user. This prevents four concurrent
  -- requests from observing the same count and creating four rows.
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user_id::text, 20261230));

  UPDATE public.user_active_sessions
  SET session_status = 'expired'
  WHERE user_id = v_user_id
    AND session_status = 'active'
    AND (expires_at <= now() OR revoked_at IS NOT NULL);

  SELECT * INTO v_existing
  FROM public.user_active_sessions
  WHERE user_id = v_user_id AND session_identifier = v_session_id
  FOR UPDATE;

  IF v_existing.id IS NOT NULL AND v_existing.session_status = 'active' AND v_existing.revoked_at IS NULL THEN
    UPDATE public.user_active_sessions
    SET last_active_at = now(), expires_at = now() + interval '30 days',
        device_identifier = coalesce(nullif(trim(p_device_identifier), ''), device_identifier),
        device_name = coalesce(nullif(trim(p_device_name), ''), device_name),
        browser_name = coalesce(nullif(trim(p_browser_name), ''), browser_name),
        operating_system = coalesce(nullif(trim(p_operating_system), ''), operating_system),
        location_metadata = coalesce(p_location_metadata, location_metadata),
        ip_address = coalesce(public.session_ip_address(), ip_address)
    WHERE id = v_existing.id
    RETURNING * INTO v_result;
    RETURN v_result;
  END IF;

  SELECT count(*) INTO v_active_count
  FROM public.user_active_sessions
  WHERE user_id = v_user_id AND session_status = 'active' AND revoked_at IS NULL AND expires_at > now();

  IF v_active_count >= 3 THEN
    RAISE EXCEPTION 'Maximum login limit reached. This account is already active on 3 devices. Please log out from an existing device before logging in again.' USING ERRCODE = 'P0001';
  END IF;

  IF v_existing.id IS NOT NULL AND v_existing.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'This Supabase session was revoked. Please sign in again.' USING ERRCODE = '42501';
  END IF;

  IF v_existing.id IS NOT NULL THEN
    UPDATE public.user_active_sessions
    SET session_status = 'active', revoked_at = NULL, last_active_at = now(),
        expires_at = now() + interval '30 days',
        device_identifier = nullif(trim(p_device_identifier), ''),
        device_name = nullif(trim(p_device_name), ''),
        browser_name = nullif(trim(p_browser_name), ''),
        operating_system = nullif(trim(p_operating_system), ''),
        location_metadata = coalesce(p_location_metadata, '{}'::jsonb),
        ip_address = public.session_ip_address()
    WHERE id = v_existing.id
    RETURNING * INTO v_result;
    RETURN v_result;
  END IF;

  INSERT INTO public.user_active_sessions (
    user_id, session_identifier, device_identifier, device_name, browser_name,
    operating_system, ip_address, location_metadata, expires_at
  ) VALUES (
    v_user_id, v_session_id, nullif(trim(p_device_identifier), ''),
    nullif(trim(p_device_name), ''), nullif(trim(p_browser_name), ''),
    nullif(trim(p_operating_system), ''), public.session_ip_address(),
    coalesce(p_location_metadata, '{}'::jsonb), now() + interval '30 days'
  )
  RETURNING * INTO v_result;
  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.touch_my_session()
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog SET row_security = off AS $$
BEGIN
  UPDATE public.user_active_sessions
  SET last_active_at = now(), expires_at = now() + interval '30 days'
  WHERE user_id = auth.uid()
    AND session_identifier = public.current_auth_session_id()
    AND session_status = 'active' AND revoked_at IS NULL AND expires_at > now();
  RETURN FOUND;
END;
$$;

CREATE OR REPLACE FUNCTION public.revoke_my_session(p_session_identifier uuid DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog SET row_security = off AS $$
BEGIN
  UPDATE public.user_active_sessions
  SET session_status = 'revoked', revoked_at = now(), last_active_at = now()
  WHERE user_id = auth.uid()
    AND session_identifier = coalesce(p_session_identifier, public.current_auth_session_id())
    AND session_status = 'active';
  RETURN FOUND;
END;
$$;

CREATE OR REPLACE FUNCTION public.revoke_other_sessions()
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog SET row_security = off AS $$
DECLARE v_count integer;
BEGIN
  UPDATE public.user_active_sessions
  SET session_status = 'revoked', revoked_at = now(), last_active_at = now()
  WHERE user_id = auth.uid()
    AND session_identifier <> public.current_auth_session_id()
    AND session_status = 'active';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- Every existing workspace authorization path flows through these helpers. A
-- revoked registry row therefore loses access to protected RPCs and RLS-backed data.
CREATE OR REPLACE FUNCTION public.get_my_workspace_role()
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth SET row_security = off AS $$
  SELECT CASE WHEN public.is_current_session_active() THEN coalesce(
    (SELECT ur.role FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.is_active LIMIT 1),
    (SELECT CASE WHEN ap.role = 'super_admin' THEN 'owner' ELSE 'administrator' END FROM public.admin_profiles ap WHERE ap.user_id = auth.uid() AND ap.is_active LIMIT 1),
    CASE WHEN EXISTS (SELECT 1 FROM public.owner_access oa WHERE oa.user_id = auth.uid()) THEN 'owner' END
  ) END;
$$;

REVOKE ALL ON FUNCTION public.current_auth_session_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.session_ip_address() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_current_session_active() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.register_my_session(text,text,text,text,jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.touch_my_session() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_my_session(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_other_sessions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_my_session(text,text,text,text,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.touch_my_session() TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_session(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_other_sessions() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_current_session_active() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_workspace_role() TO authenticated;

COMMENT ON TABLE public.user_active_sessions IS 'Backend-enforced registry of at most three active Supabase Auth sessions per user; no raw auth tokens are stored.';
