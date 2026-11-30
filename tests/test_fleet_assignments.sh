#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?DATABASE_URL must point to disposable PostgreSQL test database}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Minimal company/site/profile/vehicle fixture. Shared auth helpers may already exist from earlier CI tests.
"${PSQL[@]}" <<'SQL'
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
create schema if not exists auth;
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

create table if not exists public.companies(id uuid primary key, name text);
create table if not exists public.sites(id uuid primary key, company_id uuid not null);
create table if not exists public.profiles(
  id uuid primary key,
  company_id uuid not null,
  full_name text not null,
  role text not null,
  active boolean not null default true
);
create table if not exists public.user_sites(
  user_id uuid not null,
  site_id uuid not null,
  company_id uuid not null,
  primary key(user_id,site_id)
);
create table if not exists public.vehicles(
  id uuid primary key,
  company_id uuid not null,
  site_id uuid,
  name text not null,
  reg_no text,
  status text not null default 'available',
  created_at timestamptz not null default now(),
  foreign key(company_id) references public.companies(id) on delete cascade,
  foreign key(site_id) references public.sites(id) on delete set null
);

drop trigger if exists vehicles_assignment_status_guard on public.vehicles;
drop trigger if exists vehicles_assignment_identity_guard on public.vehicles;
drop table if exists public.fleet_vehicle_assignments cascade;

insert into public.companies(id,name) values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Fleet Test Company'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Other Fleet Company')
on conflict(id) do nothing;
insert into public.sites(id,company_id) values
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')
on conflict(id) do nothing;
insert into public.profiles(id,company_id,full_name,role,active) values
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Fleet Manager','manager',true),
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Driver One','technician',true),
 ('22222222-2222-4222-8222-222222222222','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Driver Two','technician',true),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Inactive Driver','technician',false),
 ('44444444-4444-4444-8444-444444444444','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Other Site User','technician',true),
 ('55555555-5555-4555-8555-555555555555','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Other Company User','technician',true)
on conflict(id) do update set active=excluded.active,company_id=excluded.company_id;
insert into public.user_sites(user_id,site_id,company_id) values
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('11111111-1111-4111-8111-111111111111','cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('22222222-2222-4222-8222-222222222222','cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('55555555-5555-4555-8555-555555555555','dddddddd-dddd-4ddd-8ddd-dddddddddddd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')
on conflict(user_id,site_id) do nothing;
insert into public.vehicles(id,company_id,site_id,name,reg_no,status) values
 ('66666666-6666-4666-8666-666666666666','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','Van One','VAN-001','available'),
 ('77777777-7777-4777-8777-777777777777','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','Van Two','VAN-002','available'),
 ('88888888-8888-4888-8888-888888888888','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','Service Vehicle','SV-003','in_service'),
 ('99999999-9999-4999-8999-999999999999','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','Van Four','VAN-004','available'),
 ('abababab-abab-4bab-8bab-abababababab','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','dddddddd-dddd-4ddd-8ddd-dddddddddddd','Other Company Van','OTH-001','available')
on conflict(id) do nothing;

alter table public.vehicles enable row level security;
drop policy if exists vehicles_read on public.vehicles;
create policy vehicles_read on public.vehicles for select to authenticated
using(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists vehicles_insert on public.vehicles;
create policy vehicles_insert on public.vehicles for insert to authenticated
with check(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager'));
drop policy if exists vehicles_update on public.vehicles;
create policy vehicles_update on public.vehicles for update to authenticated
using(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager'))
with check(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id))
and (select public.auth_role()) in ('owner','manager'));
grant select,insert,update on public.vehicles to authenticated;
grant select on public.profiles,public.user_sites to authenticated;
SQL

# Apply the actual Fleet assignment migration.
"${PSQL[@]}" -f "$ROOT/supabase/migrations/20261130120000_fleet_vehicle_assignment_workflow.sql"

COMPANY='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
OTHER_COMPANY='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
SITE='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
OTHER_SITE='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
MANAGER='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
DRIVER1='11111111-1111-4111-8111-111111111111'
DRIVER2='22222222-2222-4222-8222-222222222222'
INACTIVE_DRIVER='33333333-3333-4333-8333-333333333333'
UNAUTHORIZED_DRIVER='44444444-4444-4444-8444-444444444444'
OTHER_DRIVER='55555555-5555-4555-8555-555555555555'
V1='66666666-6666-4666-8666-666666666666'
V2='77777777-7777-4777-8777-777777777777'
V3='88888888-8888-4888-8888-888888888888'
V4='99999999-9999-4999-8999-999999999999'
VOTHER='abababab-abab-4bab-8bab-abababababab'

auth_sql() {
  local app_role="$1"
  local sql="$2"
  "${PSQL[@]}" -qAt -c "set role authenticated; set test.user_id='$MANAGER'; set test.company_id='$COMPANY'; set test.role='$app_role'; set test.site_id='$SITE'; $sql"
}

# Manager assignment atomically creates the assignment and changes the vehicle to In use.
A1="$(auth_sql manager "select public.assign_fleet_vehicle('$V1','$DRIVER1','Start of shift');")"
[[ -n "$A1" ]] || { echo "Assignment RPC did not return an id"; exit 1; }
vehicle_status="$("${PSQL[@]}" -Atc "select status from public.vehicles where id='$V1'")"
active_count="$("${PSQL[@]}" -Atc "select count(*) from public.fleet_vehicle_assignments where vehicle_id='$V1' and status='active'")"
[[ "$vehicle_status" == "in_use" && "$active_count" == "1" ]] || { echo "Vehicle status did not synchronize to In use"; exit 1; }

# The same vehicle and the same driver cannot be double-booked.
if auth_sql manager "select public.assign_fleet_vehicle('$V1','$DRIVER2',null);" >"$TMP/duplicate-vehicle" 2>&1; then
  echo "Expected active vehicle duplicate to fail"; exit 1
fi
if auth_sql manager "select public.assign_fleet_vehicle('$V2','$DRIVER1',null);" >"$TMP/duplicate-driver" 2>&1; then
  echo "Expected active driver duplicate to fail"; exit 1
fi

# Assignment requires an active company user who is authorized for the selected site.
if auth_sql manager "select public.assign_fleet_vehicle('$V2','$INACTIVE_DRIVER',null);" >"$TMP/inactive-driver" 2>&1; then
  echo "Expected inactive driver assignment to fail"; exit 1
fi
if auth_sql manager "select public.assign_fleet_vehicle('$V2','$UNAUTHORIZED_DRIVER',null);" >"$TMP/unauthorized-driver" 2>&1; then
  echo "Expected non-site user assignment to fail"; exit 1
fi
if auth_sql manager "select public.assign_fleet_vehicle('$V2','$OTHER_DRIVER',null);" >"$TMP/other-company-driver" 2>&1; then
  echo "Expected cross-company driver assignment to fail"; exit 1
fi
if auth_sql manager "select public.assign_fleet_vehicle('$V3','$DRIVER2',null);" >"$TMP/unavailable-vehicle" 2>&1; then
  echo "Expected in-service vehicle assignment to fail"; exit 1
fi
if auth_sql manager "select public.assign_fleet_vehicle('$VOTHER','$DRIVER2',null);" >"$TMP/other-company-vehicle" 2>&1; then
  echo "Expected cross-company vehicle assignment to fail"; exit 1
fi
if auth_sql "" "select public.assign_fleet_vehicle('$V2','$DRIVER2',null);" >"$TMP/no-role" 2>&1; then
  echo "Expected missing role to fail closed"; exit 1
fi
if auth_sql technician "select public.assign_fleet_vehicle('$V2','$DRIVER2',null);" >"$TMP/technician" 2>&1; then
  echo "Expected technician assignment to fail"; exit 1
fi

# Vehicle status and site/company cannot be changed around an active assignment.
if auth_sql manager "update public.vehicles set status='in_use' where id='$V3';" >"$TMP/manual-in-use" 2>&1; then
  echo "Expected manual In use status to fail"; exit 1
fi
if auth_sql manager "update public.vehicles set status='available' where id='$V1';" >"$TMP/manual-available" 2>&1; then
  echo "Expected active assignment to prevent manual availability change"; exit 1
fi
if auth_sql manager "update public.vehicles set site_id='$OTHER_SITE' where id='$V1';" >"$TMP/move-active-vehicle" 2>&1; then
  echo "Expected active assignment to prevent site transfer"; exit 1
fi

# Assignment table is read-only to API roles; all writes must use the guarded RPCs.
if auth_sql manager "delete from public.fleet_vehicle_assignments where id='$A1';" >"$TMP/direct-delete" 2>&1; then
  echo "Expected direct assignment DELETE to fail"; exit 1
fi
if auth_sql manager "insert into public.fleet_vehicle_assignments(company_id,site_id,vehicle_id,assigned_user_id,assigned_by,status) values ('$COMPANY','$SITE','$V2','$DRIVER2','$MANAGER','active');" >"$TMP/direct-insert" 2>&1; then
  echo "Expected direct assignment INSERT to fail"; exit 1
fi
if auth_sql manager "update public.fleet_vehicle_assignments set notes='tampered' where id='$A1';" >"$TMP/direct-update" 2>&1; then
  echo "Expected direct assignment UPDATE to fail"; exit 1
fi
if "${PSQL[@]}" -c "set role service_role; delete from public.fleet_vehicle_assignments where id='$A1';" >"$TMP/service-delete" 2>&1; then
  echo "Expected service_role assignment DELETE to fail"; exit 1
fi
if "${PSQL[@]}" -c "set role service_role; update public.fleet_vehicle_assignments set notes='tampered' where id='$A1';" >"$TMP/service-update" 2>&1; then
  echo "Expected service_role assignment UPDATE to fail"; exit 1
fi
if "${PSQL[@]}" -c "delete from public.fleet_vehicle_assignments where id='$A1';" >"$TMP/owner-delete" 2>&1; then
  echo "Expected immutable assignment trigger to reject owner DELETE"; exit 1
fi
if "${PSQL[@]}" -c "update public.fleet_vehicle_assignments set notes='tampered' where id='$A1';" >"$TMP/owner-update" 2>&1; then
  echo "Expected immutable assignment trigger to reject owner UPDATE"; exit 1
fi

# Releasing an assignment closes its history and returns the vehicle to Available.
auth_sql manager "select public.release_fleet_vehicle_assignment('$A1','Returned to depot');"
assignment_state="$("${PSQL[@]}" -Atc "select status||'|'||(released_at is not null)::text from public.fleet_vehicle_assignments where id='$A1'")"
vehicle_status="$("${PSQL[@]}" -Atc "select status from public.vehicles where id='$V1'")"
[[ "$assignment_state" == "released|true" && "$vehicle_status" == "available" ]] || { echo "Release did not close assignment and restore vehicle"; exit 1; }
if auth_sql manager "select public.release_fleet_vehicle_assignment('$A1',null);" >"$TMP/release-twice" 2>&1; then
  echo "Expected second release to fail"; exit 1
fi

# Once released, the vehicle and driver can be assigned again.
A2="$(auth_sql manager "select public.assign_fleet_vehicle('$V1','$DRIVER2',null);")"
if auth_sql manager "select public.assign_fleet_vehicle('$V2','$DRIVER2',null);" >"$TMP/duplicate-driver-after-reassign" 2>&1; then
  echo "Expected active driver uniqueness to remain enforced"; exit 1
fi
auth_sql manager "select public.release_fleet_vehicle_assignment('$A2',null);"
A3="$(auth_sql manager "select public.assign_fleet_vehicle('$V2','$DRIVER1',null);")"
auth_sql manager "select public.release_fleet_vehicle_assignment('$A3',null);"

# Concurrent attempts to book one vehicle serialize on the vehicle row; only one wins.
"${PSQL[@]}" <<'SQL'
create or replace function public.test_pause_fleet_assignment()
returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$;
create trigger aaa_test_pause_fleet_assignment before insert on public.fleet_vehicle_assignments
for each row execute function public.test_pause_fleet_assignment();
SQL
(
  auth_sql manager "select public.assign_fleet_vehicle('$V4','$DRIVER1',null);" >"$TMP/assign-a" 2>&1 && echo success >"$TMP/assign-a-result" || echo failed >"$TMP/assign-a-result"
) &
pid_a=$!
(
  auth_sql manager "select public.assign_fleet_vehicle('$V4','$DRIVER2',null);" >"$TMP/assign-b" 2>&1 && echo success >"$TMP/assign-b-result" || echo failed >"$TMP/assign-b-result"
) &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
successes="$(awk '$0=="success"{s++} END {print s+0}' "$TMP"/assign-*-result)"
failures="$(awk '$0=="failed"{s++} END {print s+0}' "$TMP"/assign-*-result)"
active_count="$("${PSQL[@]}" -Atc "select count(*) from public.fleet_vehicle_assignments where vehicle_id='$V4' and status='active'")"
vehicle_status="$("${PSQL[@]}" -Atc "select status from public.vehicles where id='$V4'")"
[[ "$successes" == "1" && "$failures" == "1" && "$active_count" == "1" && "$vehicle_status" == "in_use" ]] || {
  echo "Concurrent vehicle assignments were not serialized: successes=$successes failures=$failures active=$active_count status=$vehicle_status"; exit 1;
}
loser_message="$(cat "$TMP/assign-a" "$TMP/assign-b")"
grep -q "Vehicle is not available for assignment" <<<"$loser_message" || {
  echo "Concurrent loser did not fail on the locked vehicle availability check"; exit 1;
}

# The assignment list is tenant/site scoped.
visible_other_tenant="$(auth_sql manager "select count(*) from public.fleet_vehicle_assignments where company_id='$OTHER_COMPANY';")"
[[ "$visible_other_tenant" == "0" ]] || { echo "Fleet assignment RLS exposed another company"; exit 1; }

echo "Fleet assignment PostgreSQL regression: PASS (site/tenant guards, duplicate vehicle/driver, role checks, status sync, release, immutable history, concurrency)"
