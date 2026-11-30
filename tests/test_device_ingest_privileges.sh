#!/usr/bin/env bash
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL must point to the disposable PostgreSQL test database}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$$;

-- These stubs reproduce the exact deployed RPC signatures. CREATE FUNCTION
-- gives PUBLIC EXECUTE by default, which is the privilege this migration removes.
CREATE OR REPLACE FUNCTION public.agent_sync(text, jsonb)
RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
CREATE OR REPLACE FUNCTION public.ingest_reading(text, numeric)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN RETURN; END $$;
CREATE OR REPLACE FUNCTION public.ingest_position(text, double precision, double precision, numeric, numeric, numeric, timestamptz)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN RETURN; END $$;
SQL

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/202611300001_restrict_public_device_ingest_execute.sql"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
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
      RAISE EXCEPTION 'Expected API role lost EXECUTE on %', fn;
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
SQL

echo "Device-ingestion PUBLIC privilege regression: PASS"
