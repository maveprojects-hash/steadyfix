#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?DATABASE_URL must point to a disposable PostgreSQL test database}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
\$\$;
ALTER ROLE service_role BYPASSRLS;
create schema if not exists auth;
create table if not exists auth.users(id uuid primary key);
create table if not exists public.companies(id uuid primary key);
create table if not exists public.sites(id uuid primary key, company_id uuid not null references public.companies(id));
create or replace function auth.uid() returns uuid language sql stable as
  \$\$ select nullif(current_setting('test.user_id', true),'')::uuid \$\$;
create or replace function public.auth_company() returns uuid language sql stable as
  \$\$ select nullif(current_setting('test.company_id', true),'')::uuid \$\$;
create or replace function public.auth_site_ok(p_site_id uuid) returns boolean language sql stable as
  \$\$ select p_site_id = nullif(current_setting('test.site_id', true),'')::uuid \$\$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function public.auth_company() to authenticated;
grant execute on function public.auth_site_ok(uuid) to authenticated;
insert into public.companies values
 ('11111111-1111-4111-8111-111111111111'),
 ('22222222-2222-4222-8222-222222222222')
on conflict do nothing;
insert into public.sites values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','11111111-1111-4111-8111-111111111111'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','22222222-2222-4222-8222-222222222222')
on conflict do nothing;
insert into auth.users values
 ('aaaaaaaa-0000-4000-8000-000000000001'),
 ('bbbbbbbb-0000-4000-8000-000000000002')
on conflict do nothing;

\i $ROOT/supabase/migrations/202612100001_andy_operations_monitoring_foundation.sql

-- Service-side ingestion of one platform and two tenant incidents.
set role service_role;
insert into public.andy_monitor_checks(check_key,scope_type,status,summary)
values ('db-connectivity','platform','unknown','No observation yet');
insert into public.andy_incidents(scope_type,fingerprint,check_key,severity,title,summary)
values ('platform','platform-db-connectivity-0001','db-connectivity','critical','Platform database unavailable','Synthetic test incident');
insert into public.andy_incidents(scope_type,company_id,site_id,fingerprint,check_key,severity,title,summary)
values
 ('tenant','11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','tenant-a-incident-0001','document-delivery','warning','Tenant A delivery delay','Synthetic tenant A incident'),
 ('tenant','22222222-2222-4222-8222-222222222222','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','tenant-b-incident-0001','document-delivery','warning','Tenant B delivery delay','Synthetic tenant B incident');
insert into public.andy_incident_events(incident_id,event_type,summary)
select id,'detected','Synthetic event' from public.andy_incidents;

-- Even the current server-side writer role must not rewrite or erase event history.
DO \$\$
BEGIN
  BEGIN
    UPDATE public.andy_incident_events SET summary='tampered by service role';
    RAISE EXCEPTION 'service_role event update unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.andy_incident_events;
    RAISE EXCEPTION 'service_role event delete unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
\$\$;

-- A site from Tenant B must never be paired with Tenant A's company ID.
DO \$\$
BEGIN
  BEGIN
    insert into public.andy_incidents(scope_type,company_id,site_id,fingerprint,check_key,severity,title)
    values ('tenant','11111111-1111-4111-8111-111111111111','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','mismatched-site-company-0001','x','warning','Invalid scope');
    RAISE EXCEPTION 'Mismatched site/company pair unexpectedly accepted';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
END
\$\$;
reset role;

-- Parent incidents cannot be deleted while append-only history references them.
DO \$andy_parent_delete\$
BEGIN
  BEGIN
    DELETE FROM public.andy_incidents
    WHERE fingerprint='platform-db-connectivity-0001';
    RAISE EXCEPTION 'Incident deletion unexpectedly cascaded into event history';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
END
\$andy_parent_delete\$;

-- Tenant A sees only its own tenant incident and no platform or Tenant B incident.
set role authenticated;
select set_config('test.user_id','aaaaaaaa-0000-4000-8000-000000000001',false);
select set_config('test.company_id','11111111-1111-4111-8111-111111111111',false);
select set_config('test.site_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
DO \$\$
DECLARE n integer;
BEGIN
  select count(*) into n from public.andy_incidents;
  IF n <> 1 THEN RAISE EXCEPTION 'Tenant A expected 1 incident, saw %',n; END IF;
  IF exists(select 1 from public.andy_incidents where scope_type='platform'
      or company_id='22222222-2222-4222-8222-222222222222') THEN
    RAISE EXCEPTION 'Tenant A can read another scope';
  END IF;
  select count(*) into n from public.andy_incident_events;
  IF n <> 1 THEN RAISE EXCEPTION 'Tenant A expected 1 event, saw %',n; END IF;
END
\$\$;

-- Tenant cannot write monitoring records or mutate/delete append-only history.
DO \$\$
BEGIN
  BEGIN
    insert into public.andy_incidents(scope_type,company_id,fingerprint,check_key,severity,title)
    values ('tenant','11111111-1111-4111-8111-111111111111','forged-tenant-incident-0001','x','critical','Forged');
    RAISE EXCEPTION 'Tenant insert unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    update public.andy_incident_events set summary='tampered';
    RAISE EXCEPTION 'Tenant event update unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
\$\$;
reset role;

-- Platform-only incident rows are not visible to an ordinary authenticated user.
set role authenticated;
select set_config('test.user_id','bbbbbbbb-0000-4000-8000-000000000002',false);
select set_config('test.company_id','22222222-2222-4222-8222-222222222222',false);
select set_config('test.site_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);
DO \$\$
BEGIN
  IF exists(select 1 from public.andy_incidents where scope_type='platform') THEN
    RAISE EXCEPTION 'Tenant can read platform incident';
  END IF;
END
\$\$;
reset role;

-- Deterministic dedup key is unique within its exact scope.
set role service_role;
DO \$\$
BEGIN
  BEGIN
    insert into public.andy_incidents(scope_type,fingerprint,check_key,severity,title)
    values ('platform','platform-db-connectivity-0001','db-connectivity','critical','Duplicate');
    RAISE EXCEPTION 'Duplicate incident fingerprint unexpectedly accepted';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
END
\$\$;
reset role;
SQL
echo "Andy monitoring PostgreSQL/RLS regression: PASS"
