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
CREATE SCHEMA IF NOT EXISTS auth;
GRANT USAGE ON SCHEMA auth TO authenticated;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

DROP TABLE IF EXISTS public.user_sites CASCADE;
DROP TABLE IF EXISTS public.profiles CASCADE;
DROP TABLE IF EXISTS public.sites CASCADE;
DROP TABLE IF EXISTS public.companies CASCADE;
CREATE TABLE public.companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL
);
CREATE TABLE public.sites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  name text NOT NULL
);
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  full_name text NOT NULL,
  role text NOT NULL
);
CREATE TABLE public.user_sites (
  user_id uuid NOT NULL REFERENCES public.profiles(id),
  site_id uuid NOT NULL REFERENCES public.sites(id),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  PRIMARY KEY (user_id, site_id)
);
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT SELECT, INSERT ON public.companies, public.sites, public.profiles, public.user_sites TO authenticated;
SQL

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/migrations/202612100002_restore_signup_company_rpc.sql"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
DO $$
DECLARE
  first_user uuid := '11111111-1111-4111-8111-111111111111';
  second_user uuid := '22222222-2222-4222-8222-222222222222';
  company_id uuid;
  site_name text;
  before_count integer;
BEGIN
  IF has_function_privilege('anon', 'public.signup_company(text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon unexpectedly has EXECUTE';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.signup_company(text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated is missing EXECUTE';
  END IF;
  IF NOT has_function_privilege('service_role', 'public.signup_company(text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'service_role is missing EXECUTE';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p
    CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.oid = 'public.signup_company(text,text,text)'::regprocedure
      AND a.grantee = 0 AND a.privilege_type = 'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'PUBLIC unexpectedly has EXECUTE';
  END IF;

  -- Missing identity must fail without creating records.
  PERFORM set_config('request.jwt.claim.sub', '', true);
  BEGIN
    PERFORM public.signup_company('No identity', 'Site', 'Nobody');
    RAISE EXCEPTION 'Unauthenticated signup unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'Unauthenticated signup unexpectedly succeeded' THEN RAISE; END IF;
    IF SQLERRM <> 'Not signed in' THEN RAISE; END IF;
  END;
  IF (SELECT count(*) FROM public.companies) <> 0 THEN
    RAISE EXCEPTION 'Unauthenticated call left company data behind';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', first_user::text, true);
  company_id := public.signup_company('Acme Test', '', 'Owner One');
  IF company_id IS NULL THEN RAISE EXCEPTION 'Signup did not return company UUID'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = company_id AND name = 'Acme Test') THEN
    RAISE EXCEPTION 'Company row missing';
  END IF;
  SELECT name INTO site_name FROM public.sites WHERE company_id = company_id;
  IF site_name <> 'Main site' THEN RAISE EXCEPTION 'Empty site name fallback mismatch: %', site_name; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = first_user AND company_id = company_id AND full_name = 'Owner One' AND role = 'owner') THEN
    RAISE EXCEPTION 'Owner profile missing or incorrect';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.user_sites WHERE user_id = first_user AND company_id = company_id) THEN
    RAISE EXCEPTION 'Owner site membership missing';
  END IF;

  -- Existing profile must block a second company.
  before_count := (SELECT count(*) FROM public.companies);
  BEGIN
    PERFORM public.signup_company('Duplicate', 'Second site', 'Owner One');
    RAISE EXCEPTION 'Duplicate signup unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'Duplicate signup unexpectedly succeeded' THEN RAISE; END IF;
    IF SQLERRM <> 'Account already set up' THEN RAISE; END IF;
  END;
  IF (SELECT count(*) FROM public.companies) <> before_count THEN
    RAISE EXCEPTION 'Duplicate signup created a company';
  END IF;

  -- A late profile failure must roll back company and site inserts.
  PERFORM set_config('request.jwt.claim.sub', second_user::text, true);
  CREATE OR REPLACE FUNCTION public.reject_test_profile()
  RETURNS trigger LANGUAGE plpgsql AS $fn$
  BEGIN
    IF NEW.id = '22222222-2222-4222-8222-222222222222'::uuid THEN
      RAISE EXCEPTION 'forced profile failure';
    END IF;
    RETURN NEW;
  END
  $fn$;
  CREATE TRIGGER reject_test_profile BEFORE INSERT ON public.profiles
    FOR EACH ROW EXECUTE FUNCTION public.reject_test_profile();
  before_count := (SELECT count(*) FROM public.companies);
  BEGIN
    PERFORM public.signup_company('Rollback Test', 'Rollback Site', 'Owner Two');
    RAISE EXCEPTION 'Forced failure signup unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'Forced failure signup unexpectedly succeeded' THEN RAISE; END IF;
    IF SQLERRM <> 'forced profile failure' THEN RAISE; END IF;
  END;
  DROP TRIGGER reject_test_profile ON public.profiles;
  DROP FUNCTION public.reject_test_profile();
  IF (SELECT count(*) FROM public.companies) <> before_count THEN
    RAISE EXCEPTION 'Failed signup did not roll back company insert';
  END IF;
  IF EXISTS (SELECT 1 FROM public.sites WHERE name = 'Rollback Site') THEN
    RAISE EXCEPTION 'Failed signup did not roll back site insert';
  END IF;
END
$$;
SQL

echo "signup_company onboarding and privilege regression: PASS"
