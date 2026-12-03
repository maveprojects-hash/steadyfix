#!/usr/bin/env bash
set -euo pipefail
: "$DATABASE_URL"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X <<'SQL'
do $$ begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users(id uuid primary key);
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.user_id',true),'')::uuid $$;
create or replace function public.auth_company() returns uuid language sql stable as $$ select nullif(current_setting('test.company_id',true),'')::uuid $$;
create or replace function public.auth_site_ok(p_site_id uuid) returns boolean language sql stable as $fn$ select p_site_id is null or p_site_id=nullif(current_setting('test.site_id',true),'')::uuid $fn$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function public.auth_company() to authenticated;
grant execute on function public.auth_site_ok(uuid) to authenticated;
create table if not exists public.companies(id uuid primary key);
create table if not exists public.sites(id uuid primary key,company_id uuid not null);
create table if not exists public.documents(id uuid primary key,company_id uuid not null,site_id uuid,kind text not null,number text,total numeric(14,2) not null,paid_amount numeric(14,2) not null default 0,status text not null default 'sent');
insert into public.companies values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') on conflict do nothing;
insert into public.sites values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),('dddddddd-dddd-4ddd-8ddd-dddddddddddd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'),('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') on conflict do nothing;
insert into auth.users values ('11111111-1111-4111-8111-111111111111') on conflict do nothing;
insert into public.documents (id,company_id,site_id,kind,number,total,paid_amount,status) values
('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','invoice','PAY-001',100,0,'sent'),
('10000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','dddddddd-dddd-4ddd-8ddd-dddddddddddd','invoice','PAY-002',100,0,'sent'),
('10000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','invoice','PAY-003',100,0,'sent'),
('10000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','invoice','PAY-004',100,0,'sent'),
('10000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',null,'invoice','PAY-005',100,0,'sent') on conflict do nothing;
grant select,update on public.documents to authenticated;
alter table public.documents enable row level security;
drop policy if exists test_documents_read on public.documents;
create policy test_documents_read on public.documents for select to authenticated using(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
drop policy if exists test_documents_update on public.documents;
create policy test_documents_update on public.documents for update to authenticated
using(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)))
with check(company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));
SQL
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X -f "$ROOT/supabase/migrations/20261202180000_invoice_payment_ledger.sql"
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X <<'SQL'
-- Seed out-of-scope rows as the database owner so RLS visibility is genuinely tested.
insert into public.invoice_payments(idempotency_key,company_id,site_id,invoice_id,amount,payment_method,paid_at)
values
 ('bbbbbbbb-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','dddddddd-dddd-4ddd-8ddd-dddddddddddd','10000000-0000-4000-8000-000000000002',10,'cash','2026-12-01T10:00:00Z'),
 ('bbbbbbbb-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','10000000-0000-4000-8000-000000000004',10,'cash','2026-12-01T10:00:00Z')
on conflict do nothing;
SQL
COMPANY='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
SITE='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
USER='11111111-1111-4111-8111-111111111111'
I1='10000000-0000-4000-8000-000000000001'
I2='10000000-0000-4000-8000-000000000002'
I3='10000000-0000-4000-8000-000000000003'
I4='10000000-0000-4000-8000-000000000004'
I5='10000000-0000-4000-8000-000000000005'
KEY1='aaaaaaaa-0000-4000-8000-000000000001'
KEY2='aaaaaaaa-0000-4000-8000-000000000002'
KEY3='aaaaaaaa-0000-4000-8000-000000000003'
KEY4='aaaaaaaa-0000-4000-8000-000000000004'
KEY5='aaaaaaaa-0000-4000-8000-000000000005'
auth_sql() {
 local company="$1" site="$2" sql="$3"
 psql "$DATABASE_URL" -qAt -v ON_ERROR_STOP=1 -X -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$company'; set test.site_id='$site'; $sql"
}
R1="$(auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I1',40,'bank_transfer','REF-1','Deposit','2026-12-01T10:00:00Z','$KEY1');")"
[[ "$R1" == *'"paid_amount": 40'* && "$R1" == *'"status": "partial"'* ]] || { echo "Partial payment did not update invoice"; exit 1; }
R2="$(auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I1',40,'bank_transfer','REF-1','Deposit','2026-12-01T10:00:00Z','$KEY1');")"
[[ "$R2" == *'"idempotent": true'* ]] || { echo "Retry not idempotent"; exit 1; }
paid="$(psql "$DATABASE_URL" -Atc "select paid_amount from public.documents where id='$I1'")"
rows="$(psql "$DATABASE_URL" -Atc "select count(*) from public.invoice_payments where invoice_id='$I1'")"
[[ "$paid" == "40.00" && "$rows" == "1" ]] || { echo "Retry double-recorded payment"; exit 1; }
if auth_sql "$COMPANY" "$SITE" "update public.documents set paid_amount=41 where id='$I1';" >"$TMP/direct-paid-balance" 2>&1; then echo "Direct invoice paid_amount update unexpectedly succeeded"; exit 1; fi
if auth_sql "$COMPANY" "$SITE" "update public.documents set status='paid' where id='$I1';" >"$TMP/direct-paid-status" 2>&1; then echo "Direct invoice status transition to paid unexpectedly succeeded"; exit 1; fi
if auth_sql "$COMPANY" "$SITE" "update public.documents set status='sent' where id='$I1';" >"$TMP/direct-partial-reversal" 2>&1; then echo "Direct invoice partial-payment status reversal unexpectedly succeeded"; exit 1; fi
for payload in \
 "'$I1',41,'bank_transfer','REF-1','Deposit','2026-12-01T10:00:00Z','$KEY1'" \
 "'$I1',40,'bank_transfer','REF-1','Changed','2026-12-01T10:00:00Z','$KEY1'" \
 "'$I1',40,'bank_transfer','REF-1','Deposit','2026-12-02T10:00:00Z','$KEY1'"; do
 if auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment($payload);" >"$TMP/reused" 2>&1; then echo "Changed retry payload accepted"; exit 1; fi
done
auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I1',60,'cash',null,'Final','2026-12-02T10:00:00Z','$KEY2');" >/dev/null
status="$(psql "$DATABASE_URL" -Atc "select status||'|'||paid_amount from public.documents where id='$I1'")"
[[ "$status" == "paid|100.00" ]] || { echo "Final payment status incorrect"; exit 1; }
if auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I1',1,'cash',null,null,now(),'$KEY3');" >"$TMP/overpay" 2>&1; then echo "Overpayment accepted"; exit 1; fi
if auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I2',10,'cash',null,null,now(),'$KEY3');" >"$TMP/cross-company" 2>&1; then echo "Cross-company payment accepted"; exit 1; fi
if auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I4',10,'cash',null,null,now(),'$KEY4');" >"$TMP/cross-site" 2>&1; then echo "Cross-site payment accepted"; exit 1; fi
R5="$(auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I5',25,'cash','NULL-SITE-REF','Company-level receipt','2026-12-02T10:00:00Z','$KEY5');")"
[[ "$R5" == *'"paid_amount": 25'* && "$R5" == *'"status": "partial"'* ]] || { echo "Company-level null-site invoice payment failed"; exit 1; }
visible_null_document="$(auth_sql "$COMPANY" "$SITE" "select count(*) from public.documents where id='$I5';")"
visible_null_receipt="$(auth_sql "$COMPANY" "$SITE" "select count(*) from public.invoice_payments where invoice_id='$I5' and site_id is null;")"
[[ "$visible_null_document" == "1" && "$visible_null_receipt" == "1" ]] || { echo "Company-level null-site document or receipt not visible: $visible_null_document/$visible_null_receipt"; exit 1; }
visible_company="$(psql "$DATABASE_URL" -qAt -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$COMPANY'; set test.site_id='$SITE'; select count(*) from public.invoice_payments where company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';")"
visible_site="$(psql "$DATABASE_URL" -qAt -c "set role authenticated; set test.user_id='$USER'; set test.company_id='$COMPANY'; set test.site_id='$SITE'; select count(*) from public.invoice_payments where site_id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';")"
[[ "$visible_company" == "0" && "$visible_site" == "0" ]] || { echo "RLS leaked another company/site: $visible_company/$visible_site"; exit 1; }
for action in "insert into public.invoice_payments(company_id,site_id,invoice_id,amount) values ('$COMPANY','$SITE','$I1',1)" "update public.invoice_payments set note='tampered' where invoice_id='$I1'" "delete from public.invoice_payments where invoice_id='$I1'"; do
 if auth_sql "$COMPANY" "$SITE" "$action" >"$TMP/direct-write" 2>&1; then echo "Direct ledger write unexpectedly succeeded"; exit 1; fi
done
can_execute="$(psql "$DATABASE_URL" -Atc "select has_function_privilege('authenticated','public.record_invoice_payment(uuid,numeric,text,text,text,timestamptz,uuid)','execute')")"
[[ "$can_execute" == "t" ]] || { echo "Authenticated role cannot execute payment RPC"; exit 1; }
psql "$DATABASE_URL" <<'SQL'
create or replace function public.test_pause_invoice_payment() returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$;
create trigger aaa_test_pause_invoice_payment before insert on public.invoice_payments for each row execute function public.test_pause_invoice_payment();
SQL
(
 auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I3',60,'cash',null,'Concurrent A',now(),'aaaaaaaa-0000-4000-8000-000000000006');" >"$TMP/a" 2>&1 && echo success >"$TMP/a-result" || echo failed >"$TMP/a-result"
) &
PA=$!
(
 auth_sql "$COMPANY" "$SITE" "select public.record_invoice_payment('$I3',60,'cash',null,'Concurrent B',now(),'aaaaaaaa-0000-4000-8000-000000000007');" >"$TMP/b" 2>&1 && echo success >"$TMP/b-result" || echo failed >"$TMP/b-result"
) &
PB=$!
wait "$PA"; wait "$PB"
successes="$(grep -hxc success "$TMP"/*-result | awk '{s+=$1} END{print s+0}')"
failures="$(grep -hxc failed "$TMP"/*-result | awk '{s+=$1} END{print s+0}')"
paid="$(psql "$DATABASE_URL" -Atc "select paid_amount from public.documents where id='$I3'")"
rows="$(psql "$DATABASE_URL" -Atc "select count(*) from public.invoice_payments where invoice_id='$I3'")"
[[ "$successes" == "1" && "$failures" == "1" && "$paid" == "60.00" && "$rows" == "1" ]] || { echo "Concurrent payments not serialized: $successes/$failures/$paid/$rows"; exit 1; }
echo "Invoice payment PostgreSQL regression: PASS (partial/final, idempotency, changed payload, tenant/site isolation, null-site company invoices and receipts, RLS, direct-write denial, overpayment, concurrency)"
