#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?DATABASE_URL must point to disposable PostgreSQL test database}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Minimal tenant/auth fixture. Roles and helper functions may already exist from earlier CI regressions.
"${PSQL[@]}" <<'SQL'
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
create schema if not exists auth;
create schema if not exists private;
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('test.user_id', true),'')::uuid $$;
create or replace function public.auth_company() returns uuid language sql stable as
  $$ select nullif(current_setting('test.company_id', true),'')::uuid $$;
create or replace function public.auth_role() returns text language sql stable as
  $$ select nullif(current_setting('test.role', true),'') $$;
create or replace function public.auth_site_ok(p_site_id uuid) returns boolean language sql stable as
  $$ select p_site_id = nullif(current_setting('test.site_id', true),'')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function public.auth_company() to authenticated;
grant execute on function public.auth_role() to authenticated;
grant execute on function public.auth_site_ok(uuid) to authenticated;

create table if not exists public.sites(id uuid primary key, company_id uuid not null);
insert into public.sites(id,company_id)
values ('22222222-2222-4222-8222-222222222222','11111111-1111-4111-8111-111111111111')
on conflict (id) do update set company_id=excluded.company_id;

create table public.logistics_shipments (
  id uuid primary key,
  company_id uuid not null,
  site_id uuid not null,
  waybill_no text not null,
  tracking_no text,
  sender_name text,
  recipient_name text not null,
  recipient_phone text,
  origin_address text not null,
  destination_address text not null,
  parcel_description text,
  package_count integer not null default 1 check (package_count > 0),
  weight_kg numeric(12,3) check (weight_kg is null or weight_kg >= 0),
  service_level text not null default 'standard' check (service_level in ('standard','express','overnight','same_day')),
  status text not null default 'booked' check (status in ('booked','collected','in_transit','at_depot','out_for_delivery','delivered','exception','returned')),
  expected_delivery date,
  dispatched_at timestamptz,
  delivered_at timestamptz,
  pod_recipient_name text,
  pod_reference text,
  pod_notes text,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id,company_id,site_id)
);
create table public.logistics_tracking_events (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  site_id uuid not null,
  shipment_id uuid not null,
  event_type text not null check (event_type in ('created','status_change','scan','pod')),
  status text,
  location text,
  notes text,
  event_at timestamptz not null default now(),
  created_by uuid,
  foreign key (shipment_id,company_id,site_id)
    references public.logistics_shipments(id,company_id,site_id) on delete cascade
);
create table public.logistics_pod_signoffs (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  site_id uuid not null,
  shipment_id uuid not null unique,
  receiver_name text not null check (length(btrim(receiver_name)) between 2 and 160),
  signature_points jsonb not null check (jsonb_typeof(signature_points)='array'),
  receiver_consent boolean not null default false check (receiver_consent=true),
  reference text,
  notes text,
  signed_by uuid not null,
  signed_at timestamptz not null default now(),
  foreign key (shipment_id,company_id,site_id)
    references public.logistics_shipments(id,company_id,site_id) on delete cascade
);

alter table public.logistics_shipments enable row level security;
alter table public.logistics_tracking_events enable row level security;
alter table public.logistics_pod_signoffs enable row level security;

drop policy if exists logistics_shipments_read on public.logistics_shipments;
create policy logistics_shipments_read on public.logistics_shipments for select to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists logistics_shipments_insert on public.logistics_shipments;
create policy logistics_shipments_insert on public.logistics_shipments for insert to authenticated
with check (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and created_by=(select auth.uid()) and (select public.auth_role()) in ('owner','manager','technician','storeman'));
drop policy if exists logistics_shipments_update on public.logistics_shipments;
create policy logistics_shipments_update on public.logistics_shipments for update to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager','technician','storeman'))
with check (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager','technician','storeman'));
drop policy if exists logistics_shipments_delete on public.logistics_shipments;
create policy logistics_shipments_delete on public.logistics_shipments for delete to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager'));

drop policy if exists logistics_tracking_events_read on public.logistics_tracking_events;
create policy logistics_tracking_events_read on public.logistics_tracking_events for select to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists logistics_tracking_events_insert on public.logistics_tracking_events;
create policy logistics_tracking_events_insert on public.logistics_tracking_events for insert to authenticated
with check (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and created_by=(select auth.uid()) and (select public.auth_role()) in ('owner','manager','technician','storeman'));
drop policy if exists logistics_tracking_events_update on public.logistics_tracking_events;
create policy logistics_tracking_events_update on public.logistics_tracking_events for update to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists logistics_tracking_events_delete on public.logistics_tracking_events;
create policy logistics_tracking_events_delete on public.logistics_tracking_events for delete to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));

drop policy if exists logistics_pod_signoffs_read on public.logistics_pod_signoffs;
create policy logistics_pod_signoffs_read on public.logistics_pod_signoffs for select to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists logistics_pod_signoffs_update on public.logistics_pod_signoffs;
create policy logistics_pod_signoffs_update on public.logistics_pod_signoffs for update to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists logistics_pod_signoffs_delete on public.logistics_pod_signoffs;
create policy logistics_pod_signoffs_delete on public.logistics_pod_signoffs for delete to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));

grant select,insert,update,delete on public.logistics_shipments to anon,authenticated,service_role;
grant select,insert,update,delete on public.logistics_tracking_events to anon,authenticated,service_role;
grant select,insert,update,delete on public.logistics_pod_signoffs to anon,authenticated,service_role;

create or replace function public.logistics_record_status_event()
returns trigger language plpgsql security definer
set search_path=pg_catalog,public
as $$
begin
  if tg_op='INSERT' then
    insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,notes,created_by)
    values(new.company_id,new.site_id,new.id,'created',new.status,'Waybill created',new.created_by);
  elsif old.status is distinct from new.status then
    insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,notes,created_by)
    values(new.company_id,new.site_id,new.id,
      case when new.status='delivered' then 'pod' else 'status_change' end,
      new.status,
      case when new.status='delivered' then 'Proof of delivery recorded for '||new.pod_recipient_name
           else 'Shipment status changed from '||old.status||' to '||new.status end,
      auth.uid());
  end if;
  return new;
end;
$$;
drop trigger if exists logistics_shipments_status_event on public.logistics_shipments;
create trigger logistics_shipments_status_event after insert or update of status on public.logistics_shipments
for each row execute function public.logistics_record_status_event();
SQL

# Apply the production migration against the minimal PostgreSQL fixture.
"${PSQL[@]}" -f "$ROOT/supabase/migrations/20261130100000_logistics_audit_and_lifecycle_guards.sql"

COMPANY='11111111-1111-4111-8111-111111111111'
SITE='22222222-2222-4222-8222-222222222222'
USER='33333333-3333-4333-8333-333333333333'
S1='44444444-4444-4444-8444-444444444444'
S2='55555555-5555-4555-8555-555555555555'
SIGNATURE='[[{"x":0.1,"y":0.1},{"x":0.5,"y":0.5},{"x":0.9,"y":0.9}]]'
BAD_SIGNATURE='[[{"x":null,"y":0.1},{"x":0.5,"y":0.5}]]'

auth_sql() {
  local app_role="$1"
  local sql="$2"
  "${PSQL[@]}" -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$COMPANY'; set test.role='$app_role'; set test.site_id='$SITE'; $sql"
}

create_shipment() {
  local id="$1"
  auth_sql manager "insert into public.logistics_shipments(id,company_id,site_id,waybill_no,tracking_no,recipient_name,origin_address,destination_address,package_count,service_level,status,created_by) values ('$id','$COMPANY','$SITE','WB-$id','TR-$id','Receiver','Depot A','Depot B',1,'standard','booked','$USER');"
}

# Initial status must be booked; the normal booking flow creates the first immutable event.
if auth_sql manager "insert into public.logistics_shipments(id,company_id,site_id,waybill_no,recipient_name,origin_address,destination_address,status,created_by) values ('77777777-7777-4777-8777-777777777777','$COMPANY','$SITE','WB-BAD','Receiver','A','B','delivered','$USER');" >"$TMP/initial-status" 2>&1; then
  echo "Expected non-booked initial status to fail"; exit 1
fi
create_shipment "$S1"
create_shipment "$S2"

# Scan rows are server-timestamped, location-required and restricted to scan events.
if auth_sql technician "insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location,created_by) values ('$COMPANY','$SITE','$S1','scan','booked','','$USER');" >"$TMP/blank-scan" 2>&1; then
  echo "Expected blank scan location to fail"; exit 1
fi
if auth_sql technician "insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location,created_by) values ('$COMPANY','$SITE','$S1','scan','in_transit','Depot A','$USER');" >"$TMP/stale-scan" 2>&1; then
  echo "Expected scan with stale shipment status to fail"; exit 1
fi
auth_sql technician "insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location,event_at,created_by) values ('$COMPANY','$SITE','$S1','scan','booked','Depot A','2000-01-01','$USER');"
scan_time="$("${PSQL[@]}" -Atc "select max(event_at) from public.logistics_tracking_events where shipment_id='$S1' and event_type='scan'")"
[[ "$scan_time" > "2020-01-01" ]] || { echo "Scan timestamp was not set by the database"; exit 1; }
if auth_sql technician "insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location,created_by) values ('$COMPANY','$SITE','$S1','pod','booked','Depot A','$USER');" >"$TMP/fake-event" 2>&1; then
  echo "Expected direct lifecycle event insertion to fail"; exit 1
fi
if "${PSQL[@]}" -c "set role service_role; insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location) values ('$COMPANY','$SITE','$S1','status_change','booked','Depot A');" >"$TMP/service-event-insert" 2>&1; then
  echo "Expected service_role lifecycle-event insertion to fail"; exit 1
fi

if auth_sql technician "insert into public.logistics_pod_signoffs(company_id,site_id,shipment_id,receiver_name,signature_points,receiver_consent,signed_by) values ('$COMPANY','$SITE','$S1','Receiver','$SIGNATURE'::jsonb,true,'$USER');" >"$TMP/direct-pod-insert" 2>&1; then
  echo "Expected direct POD signoff insertion to fail"; exit 1
fi
if "${PSQL[@]}" -c "set role service_role; update public.logistics_tracking_events set notes='tampered' where shipment_id='$S1';" >"$TMP/service-event-update" 2>&1; then
  echo "Expected service_role tracking-event UPDATE to fail"; exit 1
fi
if "${PSQL[@]}" -c "set role service_role; delete from public.logistics_shipments where id='$S1';" >"$TMP/service-shipment-delete" 2>&1; then
  echo "Expected service_role shipment DELETE to fail"; exit 1
fi

# UPDATE/DELETE are denied to API roles and rejected by immutable triggers even for table owners.
if auth_sql manager "update public.logistics_tracking_events set notes='tampered' where shipment_id='$S1';" >"$TMP/event-update" 2>&1; then
  echo "Expected tracking-event UPDATE to fail"; exit 1
fi
if auth_sql manager "delete from public.logistics_tracking_events where shipment_id='$S1';" >"$TMP/event-delete" 2>&1; then
  echo "Expected tracking-event DELETE to fail"; exit 1
fi
if "${PSQL[@]}" -c "update public.logistics_tracking_events set notes='tampered' where shipment_id='$S1';" >"$TMP/event-owner-update" 2>&1; then
  echo "Expected immutable tracking trigger to reject owner UPDATE"; exit 1
fi
if "${PSQL[@]}" -c "delete from public.logistics_tracking_events where shipment_id='$S1';" >"$TMP/event-owner-delete" 2>&1; then
  echo "Expected immutable tracking trigger to reject owner DELETE"; exit 1
fi

# Technicians may progress a job but cannot edit the booked waybill identity or recipient.
if auth_sql technician "update public.logistics_shipments set recipient_name='Changed' where id='$S1';" >"$TMP/tech-edit" 2>&1; then
  echo "Expected technician booking-detail edit to fail"; exit 1
fi
auth_sql technician "update public.logistics_shipments set status='collected' where id='$S1';"
dispatch_time="$("${PSQL[@]}" -Atc "select dispatched_at from public.logistics_shipments where id='$S1'")"
[[ -n "$dispatch_time" && "$dispatch_time" != "NULL" ]] || { echo "Collection did not create a dispatch timestamp"; exit 1; }
if auth_sql manager "update public.logistics_shipments set dispatched_at='2000-01-01' where id='$S1';" >"$TMP/dispatch-edit" 2>&1; then
  echo "Expected client dispatch timestamp edit to fail"; exit 1
fi
auth_sql technician "update public.logistics_shipments set status='in_transit' where id='$S1';"
auth_sql technician "update public.logistics_shipments set status='out_for_delivery' where id='$S1';"

# Direct delivery and POD metadata writes are rejected without a valid receiver signoff.
if auth_sql manager "update public.logistics_shipments set status='delivered',delivered_at=now(),pod_recipient_name='Receiver' where id='$S1';" >"$TMP/direct-delivery" 2>&1; then
  echo "Expected delivery without signed POD to fail"; exit 1
fi
if auth_sql manager "update public.logistics_shipments set pod_recipient_name='Forged' where id='$S1';" >"$TMP/forged-pod" 2>&1; then
  echo "Expected POD metadata forgery to fail"; exit 1
fi
if auth_sql "" "select public.record_logistics_pod_signoff('$S1','Receiver','$SIGNATURE'::jsonb,null,null,true);" >"$TMP/no-role" 2>&1; then
  echo "Expected missing role to fail closed"; exit 1
fi
if auth_sql technician "select public.record_logistics_pod_signoff('$S1','Receiver','$BAD_SIGNATURE'::jsonb,null,null,true);" >"$TMP/invalid-signature" 2>&1; then
  echo "Expected null signature coordinates to fail"; exit 1
fi
auth_sql technician "select public.record_logistics_pod_signoff('$S1','Receiver','$SIGNATURE'::jsonb,null,null,true);"
status="$("${PSQL[@]}" -Atc "select status from public.logistics_shipments where id='$S1'")"
pod_count="$("${PSQL[@]}" -Atc "select count(*) from public.logistics_pod_signoffs where shipment_id='$S1'")"
pod_event_count="$("${PSQL[@]}" -Atc "select count(*) from public.logistics_tracking_events where shipment_id='$S1' and event_type='pod'")"
[[ "$status" == "delivered" && "$pod_count" == "1" && "$pod_event_count" == "1" ]] || { echo "Signed POD did not atomically deliver and append audit event"; exit 1; }
if auth_sql manager "update public.logistics_shipments set status='in_transit' where id='$S1';" >"$TMP/terminal-status" 2>&1; then
  echo "Expected delivered status to be terminal"; exit 1
fi
if auth_sql technician "insert into public.logistics_tracking_events(company_id,site_id,shipment_id,event_type,status,location,created_by) values ('$COMPANY','$SITE','$S1','scan','delivered','Depot C','$USER');" >"$TMP/terminal-scan" 2>&1; then
  echo "Expected scan after delivery to fail"; exit 1
fi
if auth_sql manager "update public.logistics_pod_signoffs set notes='tampered' where shipment_id='$S1';" >"$TMP/pod-update" 2>&1; then
  echo "Expected POD signoff UPDATE to fail"; exit 1
fi
if "${PSQL[@]}" -c "update public.logistics_pod_signoffs set notes='tampered' where shipment_id='$S1';" >"$TMP/pod-owner-update" 2>&1; then
  echo "Expected immutable POD trigger to reject owner UPDATE"; exit 1
fi
if "${PSQL[@]}" -c "delete from public.logistics_pod_signoffs where shipment_id='$S1';" >"$TMP/pod-owner-delete" 2>&1; then
  echo "Expected immutable POD trigger to reject owner DELETE"; exit 1
fi
if auth_sql manager "delete from public.logistics_shipments where id='$S1';" >"$TMP/shipment-delete" 2>&1; then
  echo "Expected shipment DELETE to fail"; exit 1
fi
if "${PSQL[@]}" -c "delete from public.logistics_shipments where id='$S1';" >"$TMP/shipment-owner-delete" 2>&1; then
  echo "Expected shipment audit-history delete guard to fail"; exit 1
fi

# Two concurrent POD submissions for one shipment serialize on the shipment row; only one signoff wins.
auth_sql manager "update public.logistics_shipments set status='collected' where id='$S2';"
auth_sql manager "update public.logistics_shipments set status='in_transit' where id='$S2';"
auth_sql manager "update public.logistics_shipments set status='out_for_delivery' where id='$S2';"
"${PSQL[@]}" <<'SQL'
create or replace function public.test_pause_pod_signoff()
returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$;
create trigger aaa_test_pause_pod_signoff before insert on public.logistics_pod_signoffs
for each row execute function public.test_pause_pod_signoff();
SQL
(
  auth_sql manager "select public.record_logistics_pod_signoff('$S2','Receiver','$SIGNATURE'::jsonb,null,null,true);" >"$TMP/pod-a" 2>&1 && echo success >"$TMP/pod-a-result" || echo failed >"$TMP/pod-a-result"
) &
pid_a=$!
(
  auth_sql manager "select public.record_logistics_pod_signoff('$S2','Receiver','$SIGNATURE'::jsonb,null,null,true);" >"$TMP/pod-b" 2>&1 && echo success >"$TMP/pod-b-result" || echo failed >"$TMP/pod-b-result"
) &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
successes="$(awk '$0=="success"{s++} END {print s+0}' "$TMP"/pod-*-result)"
failures="$(awk '$0=="failed"{s++} END {print s+0}' "$TMP"/pod-*-result)"
pod_count="$("${PSQL[@]}" -Atc "select count(*) from public.logistics_pod_signoffs where shipment_id='$S2'")"
status="$("${PSQL[@]}" -Atc "select status from public.logistics_shipments where id='$S2'")"
[[ "$successes" == "1" && "$failures" == "1" && "$pod_count" == "1" && "$status" == "delivered" ]] || {
  echo "Concurrent POD submissions were not serialized: successes=$successes failures=$failures rows=$pod_count status=$status"; exit 1;
}

echo "Logistics audit PostgreSQL regression: PASS (immutable history, scan-only inserts, role guards, legal transitions, server dispatch time, signed POD, concurrency, terminal state)"
