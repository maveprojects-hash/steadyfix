#!/usr/bin/env bash
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL must point to the PostgreSQL CI service}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Minimal schema/auth fixture to exercise the real conversion migration in PostgreSQL.
"${PSQL[@]}" <<'SQL'
create role anon nologin;
create role authenticated nologin;
create schema auth;
grant usage on schema auth to authenticated;
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('test.user_id', true),'')::uuid $$;
create or replace function public.auth_company() returns uuid language sql stable as
  $$ select nullif(current_setting('test.company_id', true),'')::uuid $$;
create or replace function public.auth_role() returns text language sql stable as
  $$ select current_setting('test.role', true) $$;
create or replace function public.auth_site_ok(p_site_id uuid) returns boolean language sql stable as
  $$ select p_site_id is null or p_site_id = nullif(current_setting('test.site_id', true),'')::uuid $$;

create table public.documents (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  site_id uuid,
  kind text not null,
  number text not null,
  customer_id uuid,
  customer_name text,
  issue_date date,
  due_date date,
  status text,
  currency text,
  vat_rate numeric,
  lines jsonb,
  notes text,
  subtotal numeric,
  vat_amount numeric,
  total numeric,
  converted_from uuid,
  reference text,
  sales_rep text,
  discount_pct numeric,
  discount_amount numeric,
  paid_amount numeric default 0
);
alter table public.documents enable row level security;
create policy documents_company_site_read on public.documents
  for select to authenticated
  using (company_id = public.auth_company() and public.auth_site_ok(site_id));
create policy documents_company_site_insert on public.documents
  for insert to authenticated
  with check (company_id = public.auth_company() and public.auth_site_ok(site_id));
create policy documents_company_site_update on public.documents
  for update to authenticated
  using (company_id = public.auth_company() and public.auth_site_ok(site_id))
  with check (company_id = public.auth_company() and public.auth_site_ok(site_id));
grant select, insert, update on public.documents to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function public.auth_company() to authenticated;
grant execute on function public.auth_role() to authenticated;
grant execute on function public.auth_site_ok(uuid) to authenticated;
SQL

# Apply the actual uniqueness migration from PR #25 and the new atomic RPC migration.
"${PSQL[@]}" -f "$ROOT/supabase/migrations/20261120130000_invoice_quote_conversion_unique.sql"
"${PSQL[@]}" -f "$ROOT/supabase/migrations/20261120150000_company_document_number_unique.sql"
"${PSQL[@]}" -f "$ROOT/supabase/migrations/20261123110000_quote_conversion_atomic_rpc.sql"

COMPANY='11111111-1111-4111-8111-111111111111'
OTHER_COMPANY='22222222-2222-4222-8222-222222222222'
SITE='33333333-3333-4333-8333-333333333333'
OTHER_SITE='44444444-4444-4444-8444-444444444444'
USER='55555555-5555-4555-8555-555555555555'
CUSTOMER='66666666-6666-4666-8666-666666666666'
Q1='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
Q2='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
Q3='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
Q4='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
Q5='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
Q6='ffffffff-ffff-4fff-8fff-ffffffffffff'

"${PSQL[@]}" <<SQL
insert into public.documents(id,company_id,site_id,kind,number,customer_id,customer_name,status,currency,vat_rate,lines,notes,subtotal,vat_amount,total,reference,sales_rep,discount_pct,discount_amount,paid_amount)
values
 ('$Q1','$COMPANY','$SITE','quote','Q-001','$CUSTOMER','Test customer','draft','ZAR',15,'[{"d":"Preventive maintenance","q":2,"p":50,"x":0}]','Acceptance fixture notes',100,15,115,'REF-001','Test sales rep',5,5,0),
 ('$Q2','$COMPANY','$SITE','quote','Q-002','$CUSTOMER','Test customer','draft','ZAR',15,'[{"d":"Preventive maintenance","q":2,"p":50,"x":0}]','Concurrent fixture notes',100,15,115,'REF-002','Test sales rep',5,5,0),
 ('$Q3','$COMPANY','$SITE','quote','Q-003','$CUSTOMER','Test customer','draft','ZAR',15,'[{"d":"Preventive maintenance","q":2,"p":50,"x":0}]','Conflict fixture notes',100,15,115,'REF-003','Test sales rep',5,5,0),
 ('$Q4','$OTHER_COMPANY','$SITE','quote','Q-004','$CUSTOMER','Other tenant','draft','ZAR',15,'[{"d":"Preventive maintenance","q":2,"p":50,"x":0}]','Other tenant notes',100,15,115,'REF-004','Other sales rep',5,5,0),
 ('$Q5','$COMPANY','$OTHER_SITE','quote','Q-005','$CUSTOMER','Other site','draft','ZAR',15,'[{"d":"Preventive maintenance","q":2,"p":50,"x":0}]','Other site notes',100,15,115,'REF-005','Other sales rep',5,5,0),
 ('$Q6','$COMPANY',null,'quote','Q-006','$CUSTOMER','Company-level customer','draft','ZAR',15,'[{"d":"Company-level maintenance","q":1,"p":100,"x":0}]','Null-site conversion fixture',100,15,115,'REF-006','Test sales rep',0,0,0);
SQL

auth_call() {
  local quote="$1" number="$2"
  "${PSQL[@]}" -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$COMPANY'; set test.role='owner'; set test.site_id='$SITE'; select public.convert_quote_to_invoice('$quote','$number');"
}

# Missing/null role must fail closed (SQL NULL must not bypass NOT IN authorization).
auth_call_without_role() {
  local quote="$1" number="$2"
  "${PSQL[@]}" -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$COMPANY'; set test.site_id='$SITE'; select public.convert_quote_to_invoice('$quote','$number');"
}

# First conversion and repeat request: exactly one invoice, second response idempotent.
if ! first="$(auth_call "$Q1" "INV-001" 2>&1)"; then
  echo "First quote conversion failed: $first" >&2
  exit 1
fi
if ! second="$(auth_call "$Q1" "INV-RETRY" 2>&1)"; then
  echo "Repeated quote conversion failed: $second" >&2
  exit 1
fi
if ! grep -q '"already_converted": false' <<<"$first"; then
  echo "Unexpected first conversion response: $first" >&2
  exit 1
fi
if ! grep -q '"already_converted": true' <<<"$second"; then
  echo "Unexpected repeated conversion response: $second" >&2
  exit 1
fi
count="$("${PSQL[@]}" -Atc "select count(*) from public.documents where kind='invoice' and converted_from='$Q1'")"
status="$("${PSQL[@]}" -Atc "select status from public.documents where id='$Q1'")"
if [[ "$count" != "1" || "$status" != "accepted" ]]; then
  echo "Conversion state mismatch: invoice_count=$count quote_status=$status first=$first second=$second" >&2
  exit 1
fi
# The invoice must carry the complete quote payload, not merely the quote id.
payload="$("${PSQL[@]}" -Atc "select (i.customer_id is not distinct from q.customer_id and i.customer_name is not distinct from q.customer_name and i.currency is not distinct from q.currency and i.vat_rate is not distinct from q.vat_rate and i.lines is not distinct from q.lines and i.notes is not distinct from q.notes and i.subtotal is not distinct from q.subtotal and i.vat_amount is not distinct from q.vat_amount and i.total is not distinct from q.total and i.reference is not distinct from q.reference and i.sales_rep is not distinct from q.sales_rep and i.discount_pct is not distinct from q.discount_pct and i.discount_amount is not distinct from q.discount_amount) from public.documents i join public.documents q on q.id=i.converted_from where q.id='$Q1' and i.kind='invoice'")"
if [[ "$payload" != "t" ]]; then
  echo "Converted invoice did not preserve the complete quote payload: $payload" >&2
  exit 1
fi

# Two concurrent requests for the same quote serialize on the quote row and cannot duplicate.
auth_call "$Q2" "INV-002A" >"$TMP/a" 2>&1 &
pid_a=$!
auth_call "$Q2" "INV-002B" >"$TMP/b" 2>&1 &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
grep -q '"already_converted": false' "$TMP/a" "$TMP/b"
grep -q '"already_converted": true' "$TMP/a" "$TMP/b"
count="$("${PSQL[@]}" -Atc "select count(*) from public.documents where kind='invoice' and converted_from='$Q2'")"
[[ "$count" == "1" ]]

# A conflicting invoice number aborts conversion atomically; the quote stays draft and no linked invoice exists.
"${PSQL[@]}" <<SQL
insert into public.documents(company_id,site_id,kind,number,customer_name,status,currency,vat_rate,lines,subtotal,vat_amount,total,paid_amount)
values ('$COMPANY','$SITE','invoice','INV-FAIL','Existing','draft','ZAR',15,'[]',1,0.15,1.15,0);
SQL
if auth_call "$Q3" "INV-FAIL" >"$TMP/fail" 2>&1; then
  echo "Expected invoice-number conflict to fail" >&2
  exit 1
fi
status="$("${PSQL[@]}" -Atc "select status from public.documents where id='$Q3'")"
count="$("${PSQL[@]}" -Atc "select count(*) from public.documents where kind='invoice' and converted_from='$Q3'")"
[[ "$status" == "draft" && "$count" == "0" ]]

# Tenant and site guards reject conversion of quotes outside the caller's scope.
if auth_call_without_role "$Q5" "INV-NO-ROLE" >"$TMP/no-role" 2>&1; then
  echo "Expected missing-role authorization to fail closed" >&2
  exit 1
fi
# Failed authorization must leave source quote untouched and create no invoice.
status="$("${PSQL[@]}" -Atc "select status from public.documents where id='$Q5'")"
count="$("${PSQL[@]}" -Atc "select count(*) from public.documents where kind='invoice' and converted_from='$Q5'")"
[[ "$status" == "draft" && "$count" == "0" ]]
if auth_call "$Q4" "INV-004" >"$TMP/tenant" 2>&1; then
  echo "Expected tenant-scoped quote lookup to fail" >&2
  exit 1
fi
if auth_call "$Q5" "INV-005" >"$TMP/site" 2>&1; then
  echo "Expected site authorization guard to fail" >&2
  exit 1
fi
# Company-level quotes with site_id NULL must convert and update atomically too.
if ! null_site_result="$(auth_call "$Q6" "INV-006" 2>&1)"; then
  echo "Company-level null-site quote conversion failed: $null_site_result" >&2
  exit 1
fi
null_site_state="$("${PSQL[@]}" -Atc "select q.status||'|'||coalesce(i.site_id::text,'NULL') from public.documents q join public.documents i on i.converted_from=q.id and i.kind='invoice' where q.id='$Q6' and q.kind='quote'")"
[[ "$null_site_state" == "accepted|NULL" ]] || { echo "Null-site quote conversion state mismatch: $null_site_state"; exit 1; }
echo "Quote conversion PostgreSQL regression: PASS (idempotency, concurrency, rollback, missing-role, tenant/site guards, null-site company quote)"
