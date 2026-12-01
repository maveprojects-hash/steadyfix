-- Record invoice payments under a row lock so concurrent payments cannot overpay an invoice.
create or replace function public.record_invoice_payment(
  p_invoice_id uuid,
  p_amount numeric
) returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_company uuid := public.auth_company();
  v_user uuid := auth.uid();
  v_invoice public.documents%rowtype;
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

  v_total := round(coalesce(v_invoice.total, 0), 2);
  v_paid := round(coalesce(v_invoice.paid_amount, 0) + p_amount, 2);
  if v_total <= 0 or v_paid > v_total then
    raise exception 'Payment exceeds the outstanding invoice balance';
  end if;

  v_status := case
    when v_paid >= v_total then 'paid'
    when v_paid > 0 then 'partial'
    else 'sent'
  end;

  update public.documents
  set paid_amount = v_paid,
      status = v_status
  where id = v_invoice.id
    and company_id = v_company
    and site_id = v_invoice.site_id
    and kind = 'invoice';

  if not found then
    raise exception 'Invoice payment could not be saved';
  end if;

  return jsonb_build_object(
    'id', v_invoice.id,
    'paid_amount', v_paid,
    'balance_due', round(v_total - v_paid, 2),
    'status', v_status
  );
end;
$$;

revoke all on function public.record_invoice_payment(uuid, numeric) from public, anon;
grant execute on function public.record_invoice_payment(uuid, numeric) to authenticated;
