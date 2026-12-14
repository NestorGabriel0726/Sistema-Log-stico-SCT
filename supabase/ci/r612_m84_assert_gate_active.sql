\set ON_ERROR_STOP on
DO $$
BEGIN
  IF to_regprocedure('public.sct_reject_revoked_session()') IS NULL THEN
    RAISE EXCEPTION 'M84_GATE_NOT_ACTIVE';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_roles r
    CROSS JOIN LATERAL unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg
    WHERE r.rolname = 'authenticator'
      AND cfg = 'pgrst.db_pre_request=public.sct_reject_revoked_session'
  ) THEN
    RAISE EXCEPTION 'M84_PRE_REQUEST_NOT_ARMED';
  END IF;
END;
$$;