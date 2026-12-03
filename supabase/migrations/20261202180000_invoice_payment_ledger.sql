-- Auditable invoice payment ledger. The RPC and ledger insert/update run atomically.
create table if not exists public.invoice_payments (
  id uuid primary key default gen_random_uuid(),
  idempotency_key uuid not null unique default gen_random_uuid(),
  company_id uuid not null,
  site_id uuid,
  invoice_id uuid not null references public.documents(id) on delete restrict,
  amount numeric(14,2) not null check (amount > 0),
  payment_method text not null default 'other'
    check (payment_method in ('cash','bank_transfer','card','cheque','online','other')),
  reference text,
  note text,
  paid_at timestamptz not null default now(),
  recorded_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create index if not exists invoice_payments_company_site_invoice_paid_at_idx
  on public.invoice_payments (company_id, site_id, invoice_id, paid_at desc);

alter table public.invoice_payments enable row level security;
drop policy if exists invoice_payments_company_site_read on public.invoice_payments;
create policy invoice_payments_company_site_read
  on public.invoice_payments for select to authenticated
  using (company_id = public.auth_company() and public.auth_site_ok(site_id));

grant select on public.invoice_payments to authenticated;
revoke insert, update, delete, truncate, references, trigger on public.invoice_payments from anon, authenticated;

drop function if exists public.record_invoice_payment(uuid, numeric);
create or replace function public.record_invoice_payment(
  p_invoice_id uuid,
  p_amount numeric,
  p_payment_method text default 'other',
  p_reference text default null,
  p_note text default null,
  p_paid_at timestamptz default now(),
  p_idempotency_key uuid default gen_random_uuid()
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_company uuid := public.auth_company();
  v_user uuid := auth.uid();
  v_invoice public.documents%rowtype;
  v_existing public.invoice_payments%rowtype;
  v_payment_id uuid;
  v_paid numeric;
  v_total numeric;
  v_status text;
begin
  if v_user is null or v_company is null then
    raise exception 'Authentication required';
  end if;
  if p_amount is null or round(p_amount, 2) <= 0 then
    raise exception 'Payment amount must be greater than zero';
  end if;
  if p_payment_method is null or p_payment_method not in ('cash','bank_transfer','card','cheque','online','other') then
    raise exception 'Unsupported payment method';
  end if;
  if p_paid_at is null or p_idempotency_key is null then
    raise exception 'Payment date and idempotency key are required';
  end if;

  select d.* into v_invoice
  from public.documents d
  where d.id = p_invoice_id
    and d.company_id = v_company
    and d.kind = 'invoice'
  for update;

  if not found then
    raise exception 'Invoice unavailable or outside your company';
  end if;
  if not public.auth_site_ok(v_invoice.site_id) then
    raise exception 'You do not have access to this invoice site';
  end if;
  if v_invoice.site_id is not null and not exists (
    select 1 from public.sites s
    where s.id = v_invoice.site_id and s.company_id = v_company
  ) then
    raise exception 'Invoice site is not part of the authenticated company';
  end if;

  -- A retry with the same key returns the original receipt and never adds the
  -- amount twice. Reusing a key for different payment data is rejected.
  select * into v_existing
  from public.invoice_payments
  where idempotency_key = p_idempotency_key
    and company_id = v_company
    and invoice_id = p_invoice_id;
  if found then
    if v_existing.invoice_id <> p_invoice_id
       or v_existing.amount <> round(p_amount,2)
       or v_existing.payment_method <> p_payment_method
       or coalesce(v_existing.reference,'') <> coalesce(nullif(trim(p_reference),''),'')
       or coalesce(v_existing.note,'') <> coalesce(nullif(trim(p_note),''),'')
       or v_existing.paid_at <> p_paid_at
       or v_existing.company_id <> v_company
       or v_existing.site_id is distinct from v_invoice.site_id then
      raise exception 'Idempotency key was already used for a different payment';
    end if;
    v_paid := round(coalesce(v_invoice.paid_amount,0),2);
    v_total := round(coalesce(v_invoice.total,0),2);
    return jsonb_build_object(
      'payment_id', v_existing.id, 'idempotent', true,
      'paid_amount', v_paid, 'balance_due', greatest(0,v_total-v_paid),
      'status', v_invoice.status
    );
  end if;

  v_total := round(coalesce(v_invoice.total, 0), 2);
  v_paid := round(coalesce(v_invoice.paid_amount, 0) + p_amount, 2);
  if v_total <= 0 or v_paid > v_total then
    raise exception 'Payment exceeds the outstanding invoice balance';
  end if;

  insert into public.invoice_payments (
    idempotency_key, company_id, site_id, invoice_id, amount,
    payment_method, reference, note, paid_at, recorded_by
  ) values (
    p_idempotency_key, v_company, v_invoice.site_id, v_invoice.id,
    round(p_amount,2), p_payment_method, nullif(trim(p_reference),''),
    nullif(trim(p_note),''), p_paid_at, v_user
  ) returning id into v_payment_id;

  v_status := case
    when v_paid >= v_total then 'paid'
    when v_paid > 0 then 'partial'
    else 'sent'
  end;

  update public.documents
  set paid_amount = v_paid, status = v_status
  where id = v_invoice.id
    and company_id = v_company
    and site_id is not distinct from v_invoice.site_id
    and kind = 'invoice';

  if not found then
    raise exception 'Invoice payment could not be saved';
  end if;

  return jsonb_build_object(
    'payment_id', v_payment_id, 'idempotent', false,
    'paid_amount', v_paid, 'balance_due', round(v_total-v_paid,2),
    'status', v_status
  );
end;
$$;

-- SECURITY DEFINER is required so clients cannot insert forged receipt rows directly;
-- the function verifies auth.uid(), company scope, and site scope before writing.
revoke all on function public.record_invoice_payment(uuid,numeric,text,text,text,timestamptz,uuid) from public, anon;
grant execute on function public.record_invoice_payment(uuid,numeric,text,text,text,timestamptz,uuid) to authenticated;


-- Paid balances must only move through the auditable payment RPC.
-- Comparing current_user with the RPC owner lets the SECURITY DEFINER function
-- update the balance while preventing authenticated clients from editing it directly.
create or replace function public.guard_invoice_paid_amount_ledger()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_rpc_owner name;
begin
  if (tg_op = 'INSERT' and new.kind = 'invoice'
      and (coalesce(new.paid_amount, 0) <> 0 or new.status in ('partial','paid')))
     or (tg_op = 'UPDATE' and new.kind = 'invoice' and (
       new.paid_amount is distinct from old.paid_amount
       or (new.status is distinct from old.status
           and (old.status in ('partial','paid') or new.status in ('partial','paid')))
     )) then
    select pg_get_userbyid(p.proowner)
      into v_rpc_owner
    from pg_proc p
    where p.oid = 'public.record_invoice_payment(uuid,numeric,text,text,text,timestamptz,uuid)'::regprocedure;

    if v_rpc_owner is null or current_user <> v_rpc_owner then
      raise exception 'Invoice payment state must be changed through record_invoice_payment';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists documents_guard_invoice_paid_amount_ledger on public.documents;
create trigger documents_guard_invoice_paid_amount_ledger
before insert or update of paid_amount, status on public.documents
for each row execute function public.guard_invoice_paid_amount_ledger();
revoke all on function public.guard_invoice_paid_amount_ledger() from public, anon, authenticated;
