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
-- Model installations where this composite key already exists. The foundation
-- migration must reuse it rather than creating a duplicate equivalent index.
create unique index if not exists sites_id_company_id_fixture_uidx
  on public.sites (id, company_id);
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

DO \$sites_index_assert\$
DECLARE
  matching_indexes integer;
BEGIN
  SELECT count(*) INTO matching_indexes
  FROM pg_index i
  WHERE i.indrelid = 'public.sites'::regclass
    AND i.indisunique
    AND i.indisvalid
    AND i.indpred IS NULL
    AND i.indexprs IS NULL
    AND i.indnkeyatts = 2
    AND i.indkey[0] = (SELECT attnum FROM pg_attribute WHERE attrelid = 'public.sites'::regclass AND attname = 'id' AND NOT attisdropped)
    AND i.indkey[1] = (SELECT attnum FROM pg_attribute WHERE attrelid = 'public.sites'::regclass AND attname = 'company_id' AND NOT attisdropped);

  IF matching_indexes <> 1 THEN
    RAISE EXCEPTION 'Expected one reusable sites(id, company_id) unique index, found %', matching_indexes;
  END IF;
END
\$sites_index_assert\$;

-- Disposable least-privilege worker prototype. This is a PostgreSQL role simulation,
-- not proof of hosted Supabase login, credential custody, or scheduler integration.
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='andy_monitor_worker') THEN
    CREATE ROLE andy_monitor_worker NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='andy_monitor_scheduler') THEN
    CREATE ROLE andy_monitor_scheduler NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
  END IF;
END
\$\$;
GRANT USAGE ON SCHEMA public TO andy_monitor_worker;
GRANT INSERT (check_key,scope_type,status,summary) ON public.andy_monitor_checks TO andy_monitor_worker;
GRANT INSERT (scope_type,fingerprint,check_key,severity,title) ON public.andy_incidents TO andy_monitor_worker;
GRANT INSERT (incident_id,event_type,summary) ON public.andy_incident_events TO andy_monitor_worker;
DROP POLICY IF EXISTS andy_worker_checks_insert ON public.andy_monitor_checks;
CREATE POLICY andy_worker_checks_insert ON public.andy_monitor_checks
  FOR INSERT TO andy_monitor_worker
  WITH CHECK (
    check_key IN ('db-connectivity','document-delivery')
    AND scope_type = 'platform' AND company_id IS NULL AND site_id IS NULL
  );
DROP POLICY IF EXISTS andy_worker_incidents_insert ON public.andy_incidents;
CREATE POLICY andy_worker_incidents_insert ON public.andy_incidents
  FOR INSERT TO andy_monitor_worker
  WITH CHECK (
    check_key IN ('db-connectivity','document-delivery')
    AND scope_type = 'platform' AND company_id IS NULL AND site_id IS NULL
  );
-- Repeat-observation prototype: expose only conflict-key metadata and the two
-- mutable counters/timestamps. Lifecycle and descriptive fields remain ungrantable.
GRANT SELECT (id,scope_type,company_id,site_id,fingerprint,check_key,last_seen_at,occurrence_count)
  ON public.andy_incidents TO andy_monitor_worker;
GRANT UPDATE (last_seen_at,occurrence_count)
  ON public.andy_incidents TO andy_monitor_worker;
DROP POLICY IF EXISTS andy_worker_incidents_repeat_read ON public.andy_incidents;
CREATE POLICY andy_worker_incidents_repeat_read ON public.andy_incidents
  FOR SELECT TO andy_monitor_worker
  USING (
    check_key IN ('db-connectivity','document-delivery')
    AND scope_type = 'platform' AND company_id IS NULL AND site_id IS NULL
  );
DROP POLICY IF EXISTS andy_worker_incidents_repeat_update ON public.andy_incidents;
CREATE POLICY andy_worker_incidents_repeat_update ON public.andy_incidents
  FOR UPDATE TO andy_monitor_worker
  USING (
    check_key IN ('db-connectivity','document-delivery')
    AND scope_type = 'platform' AND company_id IS NULL AND site_id IS NULL
  )
  WITH CHECK (
    check_key IN ('db-connectivity','document-delivery')
    AND scope_type = 'platform' AND company_id IS NULL AND site_id IS NULL
  );
DROP POLICY IF EXISTS andy_worker_events_insert ON public.andy_incident_events;
CREATE POLICY andy_worker_events_insert ON public.andy_incident_events
  FOR INSERT TO andy_monitor_worker
  WITH CHECK (
    event_type IN ('detected','repeated','severity_changed')
    AND EXISTS (
      SELECT 1 FROM public.andy_incidents i
      WHERE i.id = incident_id AND i.scope_type = 'platform'
        AND i.company_id IS NULL AND i.site_id IS NULL
    )
  );
CREATE TABLE IF NOT EXISTS public.profiles(id uuid primary key, is_admin boolean default false);
CREATE TABLE IF NOT EXISTS public.invoices(id uuid primary key, customer_data text);
CREATE TABLE IF NOT EXISTS public.wa_messages(id uuid primary key, body text);
CREATE TABLE IF NOT EXISTS public.support_tickets(id uuid primary key, message text);
INSERT INTO public.andy_incidents(id,scope_type,fingerprint,check_key,severity,title)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','platform','worker-test-seed-000001','db-connectivity','info','Worker test seed')
ON CONFLICT DO NOTHING;

-- Seed a tenant incident before testing the worker's platform-only event policy.
SET ROLE service_role;
INSERT INTO public.andy_incidents(id,scope_type,company_id,site_id,fingerprint,check_key,severity,title)
VALUES ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','tenant','22222222-2222-4222-8222-222222222222','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','worker-tenant-event-denial-seed','document-delivery','warning','Tenant event denial seed');
RESET ROLE;

-- Worker can append only registered observations/incidents/events.
SET ROLE andy_monitor_worker;
INSERT INTO public.andy_monitor_checks(check_key,scope_type,status,summary)
VALUES ('db-connectivity','platform','healthy','Synthetic worker positive test');
DO \$worker_scope_assert\$
BEGIN
  BEGIN
    INSERT INTO public.andy_monitor_checks(check_key,scope_type,company_id,status)
    VALUES ('db-connectivity','tenant','11111111-1111-4111-8111-111111111111','healthy');
    RAISE EXCEPTION 'Worker unexpectedly created a tenant-scoped observation';
  EXCEPTION WHEN insufficient_privilege OR check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.andy_incidents(scope_type,company_id,fingerprint,check_key,severity,title)
    VALUES ('tenant','11111111-1111-4111-8111-111111111111','worker-forged-tenant-0001','document-delivery','warning','Forged tenant incident');
    RAISE EXCEPTION 'Worker unexpectedly created a tenant-scoped incident';
  EXCEPTION WHEN insufficient_privilege OR check_violation THEN NULL;
  END;
END
\$worker_scope_assert\$;
INSERT INTO public.andy_incidents(scope_type,fingerprint,check_key,severity,title)
VALUES ('platform','worker-platform-incident-0001','document-delivery','warning','Synthetic worker incident');
-- Same fingerprint must update only repeat metadata, never lifecycle or content.
INSERT INTO public.andy_incidents(scope_type,fingerprint,check_key,severity,title)
VALUES ('platform','worker-platform-incident-0001','document-delivery','warning','Ignored replacement title')
ON CONFLICT (
  scope_type,
  (coalesce(company_id, '00000000-0000-0000-0000-000000000000'::uuid)),
  (coalesce(site_id, '00000000-0000-0000-0000-000000000000'::uuid)),
  fingerprint
)
DO UPDATE SET
  occurrence_count = public.andy_incidents.occurrence_count + 1,
  last_seen_at = greatest(public.andy_incidents.last_seen_at, excluded.last_seen_at);
DO \$worker_repeat_assert\$
BEGIN
  IF (SELECT occurrence_count FROM public.andy_incidents
      WHERE fingerprint='worker-platform-incident-0001') <> 2 THEN
    RAISE EXCEPTION 'Worker repeat upsert did not increment occurrence_count exactly once';
  END IF;

END
\$worker_repeat_assert\$;
INSERT INTO public.andy_incident_events(incident_id,event_type,summary)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','detected','Synthetic worker event');
DO \$worker_tenant_event_assert\$
BEGIN
  BEGIN
    INSERT INTO public.andy_incident_events(incident_id,event_type,summary)
    VALUES ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','detected','Worker must not append to tenant incident');
    RAISE EXCEPTION 'Worker unexpectedly appended an event to a tenant incident';
  EXCEPTION WHEN insufficient_privilege OR check_violation THEN NULL;
  END;
END
\$worker_tenant_event_assert\$;
DO \$\$
BEGIN
  IF (SELECT rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls OR rolinherit
        OR rolreplication OR rolcanlogin
      FROM pg_roles WHERE rolname=current_user) THEN
    RAISE EXCEPTION 'Worker role has an unsafe role attribute or unexpectedly permits login';
  END IF;
  IF has_table_privilege(current_user,'public.andy_monitor_checks','INSERT')
      OR has_table_privilege(current_user,'public.andy_incidents','INSERT')
      OR has_table_privilege(current_user,'public.andy_incident_events','INSERT') THEN
    RAISE EXCEPTION 'Worker has broad table-level INSERT instead of explicit column grants';
  END IF;
  IF has_column_privilege(current_user,'public.andy_incidents','resolved_at','INSERT')
      OR has_column_privilege(current_user,'public.andy_incidents','status','INSERT')
      OR has_column_privilege(current_user,'public.andy_incident_events','metadata','INSERT') THEN
    RAISE EXCEPTION 'Worker can insert protected lifecycle or metadata columns';
  END IF;
  BEGIN
    SELECT * FROM public.andy_incidents;
    RAISE EXCEPTION 'Worker unexpectedly read incidents';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.andy_incidents SET status='resolved';
    RAISE EXCEPTION 'Worker unexpectedly changed incident lifecycle';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.andy_incident_events;
    RAISE EXCEPTION 'Worker unexpectedly deleted event history';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SELECT * FROM public.profiles;
    RAISE EXCEPTION 'Worker unexpectedly read profiles';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SELECT * FROM public.invoices;
    RAISE EXCEPTION 'Worker unexpectedly read invoices';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SELECT * FROM public.wa_messages;
    RAISE EXCEPTION 'Worker unexpectedly read WhatsApp messages';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SELECT * FROM public.support_tickets;
    RAISE EXCEPTION 'Worker unexpectedly read support tickets';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF pg_has_role(current_user,'service_role','MEMBER') THEN
    RAISE EXCEPTION 'Worker is a member of service_role';
  END IF;
END
\$\$;
RESET ROLE;
DO \$worker_repeat_content_assert\$
BEGIN
  IF (SELECT title FROM public.andy_incidents
      WHERE fingerprint='worker-platform-incident-0001') <> 'Synthetic worker incident' THEN
    RAISE EXCEPTION 'Worker repeat upsert changed incident title';
  END IF;
END
\$worker_repeat_content_assert\$;

-- Scheduler has no monitoring-table grants and cannot assume the worker identity.
SET ROLE andy_monitor_scheduler;
DO \$\$
BEGIN
  BEGIN
    INSERT INTO public.andy_monitor_checks(check_key,scope_type,status)
    VALUES ('db-connectivity','platform','healthy');
    RAISE EXCEPTION 'Scheduler unexpectedly wrote monitoring data';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF pg_has_role(current_user,'andy_monitor_worker','MEMBER') THEN
    RAISE EXCEPTION 'Scheduler is a member of worker role';
  END IF;
END
\$\$;
RESET ROLE;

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

# Two independent sessions deliver the same fingerprint concurrently. One inserts;
# the other must take the conflict path and increment only repeat metadata.
concurrent_sql="SET ROLE andy_monitor_worker;
INSERT INTO public.andy_incidents(scope_type,fingerprint,check_key,severity,title)
VALUES ('platform','worker-concurrent-repeat-0001','document-delivery','warning','Concurrent test seed')
ON CONFLICT (
  scope_type,
  (coalesce(company_id, '00000000-0000-0000-0000-000000000000'::uuid)),
  (coalesce(site_id, '00000000-0000-0000-0000-000000000000'::uuid)),
  fingerprint
)
DO UPDATE SET
  occurrence_count = public.andy_incidents.occurrence_count + 1,
  last_seen_at = greatest(public.andy_incidents.last_seen_at, excluded.last_seen_at);"
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X -c "$concurrent_sql" &
pid_one=$!
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X -c "$concurrent_sql" &
pid_two=$!
wait "$pid_one"
wait "$pid_two"
concurrent_count="$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X -Atc "SELECT occurrence_count FROM public.andy_incidents WHERE fingerprint='worker-concurrent-repeat-0001'")"
if [[ "$concurrent_count" != "2" ]]; then
  echo "Expected exactly 2 concurrent observations, got: $concurrent_count" >&2
  exit 1
fi

echo "Andy monitoring PostgreSQL/RLS and concurrent repeat-upsert regression: PASS"

# Verify the runtime boundary: only the server-side service_role can call
# the allowlisted RPCs. No worker login or service_role credential is provisioned.
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X <<SQL
\\i $ROOT/supabase/migrations/202612100004_andy_monitor_private_api.sql
\\i $ROOT/supabase/migrations/202612110002_andy_monitor_private_api_acl_hardening.sql
DO \$rpc_acl_assert\$
BEGIN
  IF NOT has_function_privilege('service_role',
       'public.andy_record_monitor_check(text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role',
       'public.andy_record_monitor_incident(text,text,text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Server-side role is missing monitoring RPC execution';
  END IF;
  IF has_function_privilege('anon',
       'public.andy_record_monitor_check(text,text,text)', 'EXECUTE')
     OR has_function_privilege('authenticated',
       'public.andy_record_monitor_check(text,text,text)', 'EXECUTE')
     OR has_function_privilege('andy_monitor_worker',
       'public.andy_record_monitor_check(text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Untrusted role can execute monitoring RPC';
  END IF;
  IF (SELECT rolcanlogin OR rolsuper OR rolbypassrls
      FROM pg_roles WHERE rolname='andy_monitor_worker') THEN
    RAISE EXCEPTION 'Andy worker placeholder unexpectedly has login or elevated attributes';
  END IF;
  IF has_table_privilege('andy_monitor_worker','public.andy_monitor_checks','INSERT')
     OR has_table_privilege('andy_monitor_worker','public.andy_incidents','INSERT')
     OR has_table_privilege('andy_monitor_worker','public.andy_incident_events','INSERT') THEN
    RAISE EXCEPTION 'Andy worker placeholder unexpectedly has direct table writes';
  END IF;
END
\$rpc_acl_assert\$;

SET ROLE service_role;
SELECT public.andy_record_monitor_check('db-connectivity', 'healthy', 'Private RPC synthetic check');
SELECT public.andy_record_monitor_incident(
  'document-delivery',
  'private-api-regression-000001',
  'warning',
  'Private RPC regression',
  'Synthetic private API incident'
);
DO \$rpc_input_assert\$
BEGIN
  BEGIN
    PERFORM public.andy_record_monitor_check('arbitrary-key', 'healthy', 'must reject');
    RAISE EXCEPTION 'Monitoring RPC accepted an unregistered check key';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END
\$rpc_input_assert\$;
RESET ROLE;

SET ROLE andy_monitor_scheduler;
DO \$scheduler_acl_assert\$
BEGIN
  IF has_table_privilege(current_user,'public.andy_monitor_checks','INSERT')
     OR has_table_privilege(current_user,'public.andy_incidents','INSERT')
     OR has_table_privilege(current_user,'public.andy_incident_events','INSERT') THEN
    RAISE EXCEPTION 'Scheduler placeholder unexpectedly has monitoring table writes';
  END IF;
END
\$scheduler_acl_assert\$;
RESET ROLE;
SQL

echo "Andy monitoring server-side RPC privilege regression: PASS"

# Static guardrails for the server-side Edge Function and scheduled caller.
EDGE_FUNCTION="$ROOT/supabase/functions/andy-monitor/index.ts"
SCHEDULE="$ROOT/.github/workflows/andy-monitor.yml"
grep -Fq 'Deno.env.get("ANDY_MONITOR_TRIGGER_SECRET")' "$EDGE_FUNCTION"
grep -Fq 'Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")' "$EDGE_FUNCTION"
grep -Fq 'p_status: "unknown"' "$EDGE_FUNCTION"
grep -Fq 'status: "degraded"' "$EDGE_FUNCTION"
if grep -Fq 'SUPABASE_SERVICE_ROLE_KEY' "$SCHEDULE"; then
  echo "The GitHub scheduler must never hold the Supabase service-role key" >&2
  exit 1
fi

echo "Andy Edge Function secret and unknown-state static guardrails: PASS"
