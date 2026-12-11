-- Andy monitoring worker: database-side least-privilege contract only.
-- This creates a NOLOGIN role. It does NOT provision credentials, a runtime,
-- scheduler, alert delivery, or authorize production activation.
-- Apply only through the reviewed migration/release process.

begin;

do $andy_worker_role$
begin
  if not exists (select 1 from pg_roles where rolname = 'andy_monitor_worker') then
    create role andy_monitor_worker
      nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
  end if;
end
$andy_worker_role$;

alter role andy_monitor_worker
  nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;


-- Scheduler identity is separate from the worker and receives no table grants.
-- It is a NOLOGIN placeholder for future scheduling infrastructure only.
do $andy_scheduler_role$
begin
  if not exists (select 1 from pg_roles where rolname = 'andy_monitor_scheduler') then
    create role andy_monitor_scheduler
      nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
  end if;
end
$andy_scheduler_role$;

alter role andy_monitor_scheduler
  nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;

comment on role andy_monitor_scheduler is
  'NOLOGIN scheduler placeholder for future Andy monitoring orchestration; no monitoring-table grants or worker membership.';

-- Explicitly remove any stale grants or role memberships if these identities
-- already existed from an earlier non-production prototype.
revoke all on public.andy_monitor_checks from andy_monitor_scheduler;
revoke all on public.andy_incidents from andy_monitor_scheduler;
revoke all on public.andy_incident_events from andy_monitor_scheduler;
revoke andy_monitor_worker from andy_monitor_scheduler;
revoke service_role from andy_monitor_worker;
revoke andy_monitor_scheduler from andy_monitor_worker;

-- Start from no direct access, then grant only the columns needed to record
-- approved platform checks, incidents, repeat counters, and append-only events.
revoke all on public.andy_monitor_checks from andy_monitor_worker;
revoke all on public.andy_incidents from andy_monitor_worker;
revoke all on public.andy_incident_events from andy_monitor_worker;
grant usage on schema public to andy_monitor_worker;

grant insert (check_key, scope_type, status, summary)
  on public.andy_monitor_checks to andy_monitor_worker;

grant insert (scope_type, fingerprint, check_key, severity, title)
  on public.andy_incidents to andy_monitor_worker;
grant select (id, scope_type, company_id, site_id, fingerprint, check_key,
              last_seen_at, occurrence_count)
  on public.andy_incidents to andy_monitor_worker;
grant update (last_seen_at, occurrence_count)
  on public.andy_incidents to andy_monitor_worker;

grant insert (incident_id, event_type, summary)
  on public.andy_incident_events to andy_monitor_worker;

drop policy if exists andy_worker_checks_insert on public.andy_monitor_checks;
create policy andy_worker_checks_insert
  on public.andy_monitor_checks for insert to andy_monitor_worker
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_worker_incidents_insert on public.andy_incidents;
create policy andy_worker_incidents_insert
  on public.andy_incidents for insert to andy_monitor_worker
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_worker_incidents_repeat_read on public.andy_incidents;
create policy andy_worker_incidents_repeat_read
  on public.andy_incidents for select to andy_monitor_worker
  using (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_worker_incidents_repeat_update on public.andy_incidents;
create policy andy_worker_incidents_repeat_update
  on public.andy_incidents for update to andy_monitor_worker
  using (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  )
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_worker_events_insert on public.andy_incident_events;
create policy andy_worker_events_insert
  on public.andy_incident_events for insert to andy_monitor_worker
  with check (
    event_type in ('detected', 'repeated', 'severity_changed')
    and exists (
      select 1
      from public.andy_incidents i
      where i.id = incident_id
        and i.scope_type = 'platform'
        and i.company_id is null
        and i.site_id is null
    )
  );

comment on role andy_monitor_worker is
  'NOLOGIN least-privilege database role for future Andy platform monitoring only; no runtime credentials provisioned.';

commit;
