-- Andy Operations Monitoring foundation.
-- Additive, read-only for tenant users. Monitoring writes are service-side only.
-- Do not apply to production until staging acceptance and explicit release approval.

begin;

create table if not exists public.andy_monitor_checks (
  id uuid primary key default gen_random_uuid(),
  check_key text not null,
  scope_type text not null check (scope_type in ('platform','tenant')),
  company_id uuid references public.companies(id) on delete cascade,
  site_id uuid references public.sites(id) on delete cascade,
  status text not null check (status in ('healthy','degraded','failed','unknown')),
  observed_at timestamptz not null default clock_timestamp(),
  completed_at timestamptz,
  duration_ms integer check (duration_ms is null or duration_ms >= 0),
  freshness_seconds integer check (freshness_seconds is null or freshness_seconds >= 0),
  evidence_ref text,
  summary text not null default '',
  metadata jsonb not null default '{}'::jsonb,
  constraint andy_monitor_checks_scope_ck check (
    (scope_type = 'platform' and company_id is null and site_id is null)
    or (scope_type = 'tenant' and company_id is not null)
  ),
  constraint andy_monitor_checks_summary_len check (length(summary) <= 1000),
  constraint andy_monitor_checks_evidence_len check (evidence_ref is null or length(evidence_ref) <= 500)
);

create index if not exists andy_monitor_checks_scope_time_idx
  on public.andy_monitor_checks (scope_type, company_id, site_id, observed_at desc);
create index if not exists andy_monitor_checks_key_time_idx
  on public.andy_monitor_checks (check_key, observed_at desc);

create table if not exists public.andy_incidents (
  id uuid primary key default gen_random_uuid(),
  scope_type text not null check (scope_type in ('platform','tenant')),
  company_id uuid references public.companies(id) on delete cascade,
  site_id uuid references public.sites(id) on delete cascade,
  fingerprint text not null,
  check_key text not null,
  severity text not null check (severity in ('info','warning','critical')),
  status text not null default 'open'
    check (status in ('open','acknowledged','investigating','resolved','suppressed')),
  title text not null,
  summary text not null default '',
  first_seen_at timestamptz not null default clock_timestamp(),
  last_seen_at timestamptz not null default clock_timestamp(),
  occurrence_count bigint not null default 1 check (occurrence_count > 0),
  acknowledged_at timestamptz,
  acknowledged_by uuid references auth.users(id) on delete set null,
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  resolution_note text,
  metadata jsonb not null default '{}'::jsonb,
  constraint andy_incidents_scope_ck check (
    (scope_type = 'platform' and company_id is null and site_id is null)
    or (scope_type = 'tenant' and company_id is not null)
  ),
  constraint andy_incidents_title_len check (length(title) between 1 and 200),
  constraint andy_incidents_summary_len check (length(summary) <= 2000),
  constraint andy_incidents_fingerprint_len check (length(fingerprint) between 16 and 200)
);

-- Enforce that a tenant site belongs to the same company recorded on the row.
-- Reuse an existing exact (id, company_id) unique key when present. Creating a
-- second equivalent index wastes write work and triggers duplicate-index alerts.
DO $andy_sites_unique_key$
DECLARE
  id_attnum smallint;
  company_attnum smallint;
BEGIN
  SELECT attnum INTO id_attnum
  FROM pg_attribute
  WHERE attrelid = 'public.sites'::regclass AND attname = 'id' AND NOT attisdropped;

  SELECT attnum INTO company_attnum
  FROM pg_attribute
  WHERE attrelid = 'public.sites'::regclass AND attname = 'company_id' AND NOT attisdropped;

  IF id_attnum IS NULL OR company_attnum IS NULL THEN
    RAISE EXCEPTION 'public.sites must contain id and company_id columns';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_index i
    WHERE i.indrelid = 'public.sites'::regclass
      AND i.indisunique
      AND i.indisvalid
      AND i.indpred IS NULL
      AND i.indexprs IS NULL
      AND i.indnkeyatts = 2
      AND i.indkey[0] = id_attnum
      AND i.indkey[1] = company_attnum
  ) THEN
    CREATE UNIQUE INDEX sites_id_company_id_uidx
      ON public.sites (id, company_id);
  END IF;
END
$andy_sites_unique_key$;

DO $andy_site_company_fk$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.andy_monitor_checks'::regclass
      AND conname = 'andy_monitor_checks_site_company_fk'
  ) THEN
    ALTER TABLE public.andy_monitor_checks
      ADD CONSTRAINT andy_monitor_checks_site_company_fk
      FOREIGN KEY (site_id, company_id)
      REFERENCES public.sites (id, company_id)
      ON DELETE CASCADE;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.andy_incidents'::regclass
      AND conname = 'andy_incidents_site_company_fk'
  ) THEN
    ALTER TABLE public.andy_incidents
      ADD CONSTRAINT andy_incidents_site_company_fk
      FOREIGN KEY (site_id, company_id)
      REFERENCES public.sites (id, company_id)
      ON DELETE CASCADE;
  END IF;
END
$andy_site_company_fk$;


-- NULL-safe deterministic deduplication across platform, company and site scopes.
create unique index if not exists andy_incidents_dedup_uidx
  on public.andy_incidents (
    scope_type,
    coalesce(company_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(site_id, '00000000-0000-0000-0000-000000000000'::uuid),
    fingerprint
  );
create index if not exists andy_incidents_tenant_inbox_idx
  on public.andy_incidents (company_id, site_id, status, last_seen_at desc)
  where scope_type = 'tenant';

create table if not exists public.andy_incident_events (
  id uuid primary key default gen_random_uuid(),
  incident_id uuid not null references public.andy_incidents(id) on delete restrict,
  event_type text not null check (event_type in (
    'detected','repeated','severity_changed','acknowledged',
    'investigation_started','resolved','reopened','suppressed','note'
  )),
  actor_user_id uuid references auth.users(id) on delete set null,
  occurred_at timestamptz not null default clock_timestamp(),
  summary text not null default '',
  evidence_ref text,
  metadata jsonb not null default '{}'::jsonb,
  constraint andy_incident_events_summary_len check (length(summary) <= 2000)
);
create index if not exists andy_incident_events_history_idx
  on public.andy_incident_events (incident_id, occurred_at, id);

-- API clients can only read tenant-scoped incidents in their active company/site.
-- All writes are reserved for trusted server-side monitoring and response services.
alter table public.andy_monitor_checks enable row level security;
alter table public.andy_incidents enable row level security;
alter table public.andy_incident_events enable row level security;

revoke all on public.andy_monitor_checks from public, anon, authenticated;
revoke all on public.andy_incidents from public, anon, authenticated;
revoke all on public.andy_incident_events from public, anon, authenticated;

grant select on public.andy_incidents, public.andy_incident_events to authenticated;
grant select on public.andy_monitor_checks to service_role;
grant select, insert, update on public.andy_incidents to service_role;
grant select, insert on public.andy_incident_events to service_role;
grant select, insert on public.andy_monitor_checks to service_role;

drop policy if exists andy_incidents_tenant_read on public.andy_incidents;
create policy andy_incidents_tenant_read
  on public.andy_incidents for select to authenticated
  using (
    scope_type = 'tenant'
    and company_id = (select public.auth_company())
    and (site_id is null or (select public.auth_site_ok(site_id)))
  );

drop policy if exists andy_incident_events_tenant_read on public.andy_incident_events;
create policy andy_incident_events_tenant_read
  on public.andy_incident_events for select to authenticated
  using (
    exists (
      select 1 from public.andy_incidents i
      where i.id = andy_incident_events.incident_id
        and i.scope_type = 'tenant'
        and i.company_id = (select public.auth_company())
        and (i.site_id is null or (select public.auth_site_ok(i.site_id)))
    )
  );

-- Immutable event history: even service_role must use INSERT, never UPDATE/DELETE.
revoke update, delete, truncate on public.andy_incident_events from anon, authenticated, service_role;

comment on table public.andy_monitor_checks is
  'Append-only Andy monitor observations. Unknown or stale telemetry must never be represented as healthy.';
comment on table public.andy_incidents is
  'Deduplicated Andy incidents. Tenant rows are readable only within the active company/site; platform rows are service-side only.';
comment on table public.andy_incident_events is
  'Append-only incident lifecycle history. API roles cannot update or delete events.';

commit;
