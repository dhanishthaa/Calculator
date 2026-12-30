-- ISTH: secure browser sessions with backend-enforced ten-hour inactivity expiry.
-- Additive compatibility migration. Existing session rows, roles, and business data remain intact.

CREATE OR REPLACE FUNCTION public.is_current_session_active()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth
SET row_security = off AS $$
  SELECT auth.uid() IS NOT NULL
    AND public.current_auth_session_id() IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.user_active_sessions s
      WHERE s.user_id = auth.uid()
        AND s.session_identifier = public.current_auth_session_id()
        AND s.session_status = 'active'
        AND s.revoked_at IS NULL
        AND s.expires_at > now()
        AND s.last_active_at > now() - interval '10 hours'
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
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog
SET row_security = off AS $$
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

  PERFORM pg_advisory_xact_lock(hashtextextended(v_user_id::text, 20261230));

  UPDATE public.user_active_sessions
  SET session_status = 'expired'
  WHERE user_id = v_user_id
    AND session_status = 'active'
    AND (expires_at <= now() OR revoked_at IS NOT NULL OR last_active_at <= now() - interval '10 hours');

  SELECT * INTO v_existing
  FROM public.user_active_sessions
  WHERE user_id = v_user_id AND session_identifier = v_session_id
  FOR UPDATE;

  IF v_existing.id IS NOT NULL AND v_existing.session_status = 'active' AND v_existing.revoked_at IS NULL THEN
    UPDATE public.user_active_sessions
    SET last_active_at = now(), expires_at = now() + interval '10 hours',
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
  WHERE user_id = v_user_id AND session_status = 'active'
    AND revoked_at IS NULL AND expires_at > now()
    AND last_active_at > now() - interval '10 hours';

  IF v_active_count >= 3 THEN
    RAISE EXCEPTION 'Maximum login limit reached. This account is already active on 3 devices. Please log out from an existing device before logging in again.' USING ERRCODE = 'P0001';
  END IF;

  IF v_existing.id IS NOT NULL AND v_existing.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'This Supabase session was revoked. Please sign in again.' USING ERRCODE = '42501';
  END IF;

  IF v_existing.id IS NOT NULL THEN
    UPDATE public.user_active_sessions
    SET session_status = 'active', revoked_at = NULL, last_active_at = now(),
        expires_at = now() + interval '10 hours',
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
    coalesce(p_location_metadata, '{}'::jsonb), now() + interval '10 hours'
  )
  RETURNING * INTO v_result;
  RETURN v_result;
END;
$$;

-- Remove the previous no-argument heartbeat overload. It could otherwise keep
-- an inactive session alive indefinitely when called by an older client.
DROP FUNCTION IF EXISTS public.touch_my_session();

CREATE OR REPLACE FUNCTION public.touch_my_session(p_meaningful_activity boolean DEFAULT true)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog
SET row_security = off AS $$
BEGIN
  IF NOT coalesce(p_meaningful_activity, false) THEN
    RETURN public.is_current_session_active();
  END IF;

  UPDATE public.user_active_sessions
  SET last_active_at = now(), expires_at = now() + interval '10 hours'
  WHERE user_id = auth.uid()
    AND session_identifier = public.current_auth_session_id()
    AND session_status = 'active'
    AND revoked_at IS NULL
    AND expires_at > now()
    AND last_active_at > now() - interval '10 hours';
  RETURN FOUND;
END;
$$;

CREATE OR REPLACE FUNCTION public.validate_my_session()
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_catalog
SET row_security = off AS $$
DECLARE
  v_active boolean;
BEGIN
  UPDATE public.user_active_sessions
  SET session_status = 'expired'
  WHERE user_id = auth.uid()
    AND session_identifier = public.current_auth_session_id()
    AND session_status = 'active'
    AND (expires_at <= now() OR revoked_at IS NOT NULL OR last_active_at <= now() - interval '10 hours');

  v_active := public.is_current_session_active();
  RETURN coalesce(v_active, false);
END;
$$;

REVOKE ALL ON FUNCTION public.validate_my_session() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.validate_my_session() TO authenticated;
REVOKE ALL ON FUNCTION public.touch_my_session(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.touch_my_session(boolean) TO authenticated;

COMMENT ON FUNCTION public.validate_my_session() IS 'Validates and lazily expires the current session after ten hours without meaningful activity.';
COMMENT ON FUNCTION public.touch_my_session(boolean) IS 'Updates the server inactivity deadline only for meaningful authenticated activity.';
