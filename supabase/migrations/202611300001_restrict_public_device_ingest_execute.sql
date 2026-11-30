-- Restrict device-key SECURITY DEFINER ingestion functions to the explicit
-- API roles that the application already uses. The anonymous device/gateway
-- endpoints remain available; only the implicit PUBLIC grant is removed.
REVOKE EXECUTE ON FUNCTION public.agent_sync(text, jsonb) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.ingest_reading(text, numeric) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.ingest_position(text, double precision, double precision, numeric, numeric, numeric, timestamptz) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.agent_sync(text, jsonb)
  TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.ingest_reading(text, numeric)
  TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.ingest_position(text, double precision, double precision, numeric, numeric, numeric, timestamptz)
  TO anon, authenticated, service_role;

-- Fail the migration if an explicit device role lost access or PUBLIC still
-- has EXECUTE. This guards the live tracker/gateway contract.
DO $$
DECLARE
  fn regprocedure;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'public.agent_sync(text,jsonb)'::regprocedure,
    'public.ingest_reading(text,numeric)'::regprocedure,
    'public.ingest_position(text,double precision,double precision,numeric,numeric,numeric,timestamptz)'::regprocedure
  ]
  LOOP
    IF NOT has_function_privilege('anon', fn, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', fn, 'EXECUTE')
       OR NOT has_function_privilege('service_role', fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'Required device-ingestion role lost EXECUTE on %', fn;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM pg_proc p
      CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
      WHERE p.oid = fn
        AND a.grantee = 0
        AND a.privilege_type = 'EXECUTE'
    ) THEN
      RAISE EXCEPTION 'PUBLIC still has EXECUTE on %', fn;
    END IF;
  END LOOP;
END
$$;
