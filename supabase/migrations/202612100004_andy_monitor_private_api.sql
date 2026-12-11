-- Andy monitor private API boundary.
-- The worker can execute only two narrowly validated SECURITY DEFINER entrypoints.
-- It receives no USAGE on public and no direct table privileges.
-- This is database isolation only; it does not provision a login, scheduler, or runtime.

begin;

do $roles$
begin
  if not exists (select 1 from pg_roles where rolname = 'andy_monitor_worker') then
    create role andy_monitor_worker
      nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'andy_monitor_writer') then
    create role andy_monitor_writer
      nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'andy_monitor_scheduler') then
    create role andy_monitor_scheduler
      nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
  end if;
end
$roles$;

alter role andy_monitor_worker nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
alter role andy_monitor_writer nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
alter role andy_monitor_scheduler nologin nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;

-- Never let runtime identities inherit one another or service_role.
revoke andy_monitor_writer from andy_monitor_worker;
revoke andy_monitor_worker from andy_monitor_scheduler;
revoke andy_monitor_writer from andy_monitor_scheduler;
revoke service_role from andy_monitor_worker;
revoke service_role from andy_monitor_writer;
revoke service_role from andy_monitor_scheduler;

-- Remove direct table access from the runtime identity, including grants that
-- may have been introduced by the earlier prototype migration.
revoke all on public.andy_monitor_checks from andy_monitor_worker;
revoke all on public.andy_incidents from andy_monitor_worker;
revoke all on public.andy_incident_events from andy_monitor_worker;
revoke usage on schema public from andy_monitor_worker;

-- The private writer owns the narrow table grants and RLS policies. It is NOLOGIN.
grant usage on schema public to andy_monitor_writer;
grant insert (check_key, scope_type, status, summary)
  on public.andy_monitor_checks to andy_monitor_writer;
grant insert (scope_type, fingerprint, check_key, severity, title, summary)
  on public.andy_incidents to andy_monitor_writer;
grant select (id, scope_type, company_id, site_id, fingerprint, check_key,
              last_seen_at, occurrence_count)
  on public.andy_incidents to andy_monitor_writer;
grant update (last_seen_at, occurrence_count)
  on public.andy_incidents to andy_monitor_writer;
grant insert (incident_id, event_type, summary)
  on public.andy_incident_events to andy_monitor_writer;

drop policy if exists andy_worker_checks_insert on public.andy_monitor_checks;
drop policy if exists andy_worker_incidents_insert on public.andy_incidents;
drop policy if exists andy_worker_incidents_repeat_read on public.andy_incidents;
drop policy if exists andy_worker_incidents_repeat_update on public.andy_incidents;
drop policy if exists andy_worker_events_insert on public.andy_incident_events;

drop policy if exists andy_writer_checks_insert on public.andy_monitor_checks;
create policy andy_writer_checks_insert
  on public.andy_monitor_checks for insert to andy_monitor_writer
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_writer_incidents_insert on public.andy_incidents;
create policy andy_writer_incidents_insert
  on public.andy_incidents for insert to andy_monitor_writer
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_writer_incidents_repeat_read on public.andy_incidents;
create policy andy_writer_incidents_repeat_read
  on public.andy_incidents for select to andy_monitor_writer
  using (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_writer_incidents_repeat_update on public.andy_incidents;
create policy andy_writer_incidents_repeat_update
  on public.andy_incidents for update to andy_monitor_writer
  using (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  )
  with check (
    check_key in ('db-connectivity', 'document-delivery')
    and scope_type = 'platform' and company_id is null and site_id is null
  );

drop policy if exists andy_writer_events_insert on public.andy_incident_events;
create policy andy_writer_events_insert
  on public.andy_incident_events for insert to andy_monitor_writer
  with check (
    event_type in ('detected', 'repeated')
    and exists (
      select 1 from public.andy_incidents i
      where i.id = incident_id
        and i.scope_type = 'platform'
        and i.company_id is null
        and i.site_id is null
    )
  );

create schema if not exists andy_private;
revoke all on schema andy_private from public, anon, authenticated;
grant usage on schema andy_private to andy_monitor_worker;

create or replace function andy_private.record_check(
  p_check_key text,
  p_status text,
  p_summary text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_id uuid;
begin
  if p_check_key not in ('db-connectivity', 'document-delivery') then
    raise exception 'Unsupported monitoring check key' using errcode = '22023';
  end if;
  if p_status not in ('healthy', 'degraded', 'failed', 'unknown') then
    raise exception 'Unsupported monitoring status' using errcode = '22023';
  end if;
  if p_summary is null or length(p_summary) > 1000 then
    raise exception 'Invalid monitoring summary' using errcode = '22023';
  end if;

  insert into public.andy_monitor_checks(check_key, scope_type, status, summary)
  values (p_check_key, 'platform', p_status, p_summary)
  returning id into v_id;
  return v_id;
end
$function$;

create or replace function andy_private.record_incident(
  p_check_key text,
  p_fingerprint text,
  p_severity text,
  p_title text,
  p_summary text default ''
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_id uuid;
  v_occurrences bigint;
begin
  if p_check_key not in ('db-connectivity', 'document-delivery') then
    raise exception 'Unsupported monitoring check key' using errcode = '22023';
  end if;
  if p_fingerprint is null or length(p_fingerprint) not between 16 and 200 then
    raise exception 'Invalid incident fingerprint' using errcode = '22023';
  end if;
  if p_severity not in ('info', 'warning', 'critical') then
    raise exception 'Unsupported incident severity' using errcode = '22023';
  end if;
  if p_title is null or length(p_title) not between 1 and 200 then
    raise exception 'Invalid incident title' using errcode = '22023';
  end if;
  if p_summary is null or length(p_summary) > 2000 then
    raise exception 'Invalid incident summary' using errcode = '22023';
  end if;

  insert into public.andy_incidents(
    scope_type, fingerprint, check_key, severity, title, summary
  )
  values ('platform', p_fingerprint, p_check_key, p_severity, p_title, p_summary)
  on conflict (
    scope_type,
    (coalesce(company_id, '00000000-0000-0000-0000-000000000000'::uuid)),
    (coalesce(site_id, '00000000-0000-0000-0000-000000000000'::uuid)),
    fingerprint
  )
  do update set
    occurrence_count = public.andy_incidents.occurrence_count + 1,
    last_seen_at = greatest(public.andy_incidents.last_seen_at, excluded.last_seen_at)
  returning id, occurrence_count into v_id, v_occurrences;

  insert into public.andy_incident_events(incident_id, event_type, summary)
  values (
    v_id,
    case when v_occurrences = 1 then 'detected' else 'repeated' end,
    case when v_occurrences = 1 then 'Incident detected' else 'Incident observed again' end
  );
  return v_id;
end
$function$;

-- Transfer function ownership to a non-login role with only the required grants.
grant create on schema andy_private to andy_monitor_writer;
alter function andy_private.record_check(text, text, text) owner to andy_monitor_writer;
alter function andy_private.record_incident(text, text, text, text, text) owner to andy_monitor_writer;
revoke create on schema andy_private from andy_monitor_writer;

revoke all on function andy_private.record_check(text, text, text) from public, anon, authenticated;
revoke all on function andy_private.record_incident(text, text, text, text, text) from public, anon, authenticated;
grant execute on function andy_private.record_check(text, text, text) to andy_monitor_worker;
grant execute on function andy_private.record_incident(text, text, text, text, text) to andy_monitor_worker;

comment on schema andy_private is
  'Private, allowlisted Andy monitoring API. Runtime role has no public-schema access or direct monitoring-table privileges.';
comment on role andy_monitor_writer is
  'NOLOGIN SECURITY DEFINER owner for the allowlisted Andy monitoring API; narrowly scoped monitoring-table grants only.';
comment on role andy_monitor_worker is
  'NOLOGIN caller of private Andy monitoring functions only; no public schema usage or direct table grants.';

commit;
