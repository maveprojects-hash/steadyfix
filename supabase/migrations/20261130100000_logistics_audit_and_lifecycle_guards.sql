-- Enforce append-only Logistics audit history, guarded shipment lifecycle and signed POD at the database boundary.
begin;

-- No anonymous access to operational Logistics records. Shipment deletion is not an application capability.
revoke all on table public.logistics_shipments from public, anon, authenticated, service_role;
grant select, insert, update on table public.logistics_shipments to authenticated, service_role;
drop policy if exists logistics_shipments_delete on public.logistics_shipments;

-- Tracking and receiver signoff records are append-only. Keep read/insert for authenticated scans and
-- service-side lifecycle events, but remove UPDATE/DELETE/TRUNCATE from every API role.
revoke all on table public.logistics_tracking_events from public, anon, authenticated, service_role;
grant select, insert on table public.logistics_tracking_events to authenticated;
grant select on table public.logistics_tracking_events to service_role;
drop policy if exists logistics_tracking_events_update on public.logistics_tracking_events;
drop policy if exists logistics_tracking_events_delete on public.logistics_tracking_events;

revoke all on table public.logistics_pod_signoffs from public, anon, authenticated, service_role;
grant select on table public.logistics_pod_signoffs to authenticated, service_role;
drop policy if exists logistics_pod_signoffs_update on public.logistics_pod_signoffs;
drop policy if exists logistics_pod_signoffs_delete on public.logistics_pod_signoffs;

-- User-created history is limited to real scans at the shipment's current non-terminal status.
drop policy if exists logistics_tracking_events_insert on public.logistics_tracking_events;
create policy logistics_tracking_events_insert on public.logistics_tracking_events
for insert to authenticated
with check (
  company_id = (select public.auth_company())
  and (select public.auth_site_ok(site_id))
  and created_by = (select auth.uid())
  and coalesce((select public.auth_role()), '') in ('owner','manager','technician','storeman')
  and event_type = 'scan'
  and nullif(btrim(location), '') is not null
  and length(btrim(location)) <= 240
  and (notes is null or length(notes) <= 2000)
  and exists (
    select 1 from public.logistics_shipments s
    where s.id = logistics_tracking_events.shipment_id
      and s.company_id = logistics_tracking_events.company_id
      and s.site_id = logistics_tracking_events.site_id
      and s.status is not distinct from logistics_tracking_events.status
      and s.status not in ('delivered','returned')
  )
);

create or replace function public.validate_logistics_shipment()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare v_site_company uuid;
begin
  select company_id into v_site_company from public.sites where id = new.site_id;
  if not found or v_site_company is distinct from new.company_id then
    raise exception 'Shipment site must belong to the same company';
  end if;
  if nullif(btrim(new.waybill_no), '') is null or length(new.waybill_no) > 120 then
    raise exception 'A valid waybill number is required';
  end if;
  if nullif(btrim(new.recipient_name), '') is null or length(new.recipient_name) > 160 then
    raise exception 'A valid recipient name is required';
  end if;
  if nullif(btrim(new.origin_address), '') is null or length(new.origin_address) > 500 then
    raise exception 'A valid collection address is required';
  end if;
  if nullif(btrim(new.destination_address), '') is null or length(new.destination_address) > 500 then
    raise exception 'A valid delivery address is required';
  end if;
  if new.recipient_phone is not null and length(new.recipient_phone) > 60 then
    raise exception 'Recipient phone number is too long';
  end if;
  if new.parcel_description is not null and length(new.parcel_description) > 1000 then
    raise exception 'Parcel description is too long';
  end if;
  if new.package_count is null or new.package_count < 1 or new.package_count > 10000 then
    raise exception 'Package count must be between 1 and 10000';
  end if;
  if new.weight_kg is not null and (new.weight_kg < 0 or new.weight_kg > 1000000) then
    raise exception 'Shipment weight must be between 0 and 1000000 kg';
  end if;
  if new.service_level not in ('standard','express','overnight','same_day') then
    raise exception 'Invalid shipment service level';
  end if;
  new.updated_at := statement_timestamp();
  return new;
end;
$$;
revoke all on function public.validate_logistics_shipment() from public, anon, authenticated;
drop trigger if exists logistics_shipments_validate on public.logistics_shipments;
create trigger logistics_shipments_validate
before insert or update on public.logistics_shipments
for each row execute function public.validate_logistics_shipment();

create or replace function public.guard_logistics_shipment_initial_status()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
begin
  if new.status is distinct from 'booked' then
    raise exception 'New shipments must begin in booked status';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_shipment_initial_status() from public, anon, authenticated;
drop trigger if exists logistics_shipments_initial_status_guard on public.logistics_shipments;
create trigger logistics_shipments_initial_status_guard
before insert on public.logistics_shipments
for each row execute function public.guard_logistics_shipment_initial_status();

create or replace function public.guard_logistics_shipment_identity()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
begin
  if new.id is distinct from old.id
    or new.company_id is distinct from old.company_id
    or new.site_id is distinct from old.site_id
    or new.waybill_no is distinct from old.waybill_no
    or new.created_by is distinct from old.created_by
    or new.created_at is distinct from old.created_at then
    raise exception 'Shipment identity, company, site and waybill cannot be changed after booking';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_shipment_identity() from public, anon, authenticated;
drop trigger if exists logistics_shipments_identity_guard on public.logistics_shipments;
create trigger logistics_shipments_identity_guard
before update on public.logistics_shipments
for each row execute function public.guard_logistics_shipment_identity();

create or replace function public.guard_logistics_shipment_role_updates()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
declare v_role text := public.auth_role();
begin
  if v_role in ('owner','manager') then
    return new;
  end if;
  if v_role is null or v_role not in ('technician','storeman') then
    raise exception 'You are not allowed to update this shipment';
  end if;
  if new.id is distinct from old.id
    or new.company_id is distinct from old.company_id
    or new.site_id is distinct from old.site_id
    or new.waybill_no is distinct from old.waybill_no
    or new.tracking_no is distinct from old.tracking_no
    or new.sender_name is distinct from old.sender_name
    or new.recipient_name is distinct from old.recipient_name
    or new.recipient_phone is distinct from old.recipient_phone
    or new.origin_address is distinct from old.origin_address
    or new.destination_address is distinct from old.destination_address
    or new.parcel_description is distinct from old.parcel_description
    or new.package_count is distinct from old.package_count
    or new.weight_kg is distinct from old.weight_kg
    or new.service_level is distinct from old.service_level
    or new.expected_delivery is distinct from old.expected_delivery
    or new.created_by is distinct from old.created_by
    or new.created_at is distinct from old.created_at then
    raise exception 'Only owners and managers may edit shipment booking details';
  end if;
  if (new.delivered_at is distinct from old.delivered_at
      or new.pod_recipient_name is distinct from old.pod_recipient_name
      or new.pod_reference is distinct from old.pod_reference
      or new.pod_notes is distinct from old.pod_notes)
    and not exists (
      select 1 from public.logistics_pod_signoffs p
      where p.shipment_id = new.id
        and p.company_id = new.company_id
        and p.site_id = new.site_id
        and p.receiver_consent = true
        and p.signed_at = new.delivered_at
        and btrim(p.receiver_name) = btrim(new.pod_recipient_name)
        and p.reference is not distinct from nullif(btrim(new.pod_reference), '')
        and p.notes is not distinct from nullif(btrim(new.pod_notes), '')
    ) then
    raise exception 'POD details may only be changed by a valid receiver signoff';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_shipment_role_updates() from public, anon, authenticated;
drop trigger if exists logistics_shipments_role_update_guard on public.logistics_shipments;
create trigger logistics_shipments_role_update_guard
before update on public.logistics_shipments
for each row execute function public.guard_logistics_shipment_role_updates();

create or replace function public.guard_logistics_shipment_status_transition()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if old.status is not distinct from new.status then
    return new;
  end if;
  if old.status in ('delivered','returned') then
    raise exception 'Terminal shipment status cannot be changed';
  end if;
  if not (
    (old.status = 'booked' and new.status in ('collected','exception')) or
    (old.status = 'collected' and new.status in ('in_transit','exception')) or
    (old.status = 'in_transit' and new.status in ('at_depot','out_for_delivery','exception')) or
    (old.status = 'at_depot' and new.status in ('out_for_delivery','in_transit','exception')) or
    (old.status = 'out_for_delivery' and new.status in ('delivered','at_depot','exception')) or
    (old.status = 'exception' and new.status in ('booked','collected','in_transit','at_depot','out_for_delivery','returned'))
  ) then
    raise exception 'Invalid shipment status transition: % -> %', old.status, new.status;
  end if;
  if new.status = 'delivered' and not exists (
    select 1 from public.logistics_pod_signoffs p
    where p.shipment_id = new.id
      and p.company_id = new.company_id
      and p.site_id = new.site_id
      and p.receiver_consent = true
      and length(btrim(p.receiver_name)) >= 2
      and p.signed_at = new.delivered_at
      and btrim(p.receiver_name) = btrim(new.pod_recipient_name)
      and p.reference is not distinct from nullif(btrim(new.pod_reference), '')
      and p.notes is not distinct from nullif(btrim(new.pod_notes), '')
  ) then
    raise exception 'Shipment delivery requires a valid signed proof of delivery';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_shipment_status_transition() from public, anon, authenticated;
drop trigger if exists logistics_shipments_status_transition_guard on public.logistics_shipments;
create trigger logistics_shipments_status_transition_guard
before update of status on public.logistics_shipments
for each row execute function public.guard_logistics_shipment_status_transition();

create or replace function public.guard_logistics_pod_metadata()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if (tg_op = 'INSERT' and (
       new.delivered_at is not null or new.pod_recipient_name is not null
       or new.pod_reference is not null or new.pod_notes is not null
     ))
     or (tg_op = 'UPDATE' and (
       new.delivered_at is distinct from old.delivered_at
       or new.pod_recipient_name is distinct from old.pod_recipient_name
       or new.pod_reference is distinct from old.pod_reference
       or new.pod_notes is distinct from old.pod_notes
     )) then
    if not exists (
      select 1 from public.logistics_pod_signoffs p
      where p.shipment_id = new.id
        and p.company_id = new.company_id
        and p.site_id = new.site_id
        and p.receiver_consent = true
        and length(btrim(p.receiver_name)) >= 2
        and p.signed_at = new.delivered_at
        and btrim(p.receiver_name) = btrim(new.pod_recipient_name)
        and p.reference is not distinct from nullif(btrim(new.pod_reference), '')
        and p.notes is not distinct from nullif(btrim(new.pod_notes), '')
    ) then
      raise exception 'POD metadata must match a valid receiver signoff';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_pod_metadata() from public, anon, authenticated;
drop trigger if exists logistics_shipments_pod_metadata_guard on public.logistics_shipments;
create trigger logistics_shipments_pod_metadata_guard
before insert or update on public.logistics_shipments
for each row execute function public.guard_logistics_pod_metadata();

create or replace function public.guard_logistics_dispatch_timestamp()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
begin
  if tg_op = 'INSERT' then
    if new.dispatched_at is not null then
      raise exception 'Dispatch timestamp is database-owned';
    end if;
    return new;
  end if;
  if old.status is distinct from new.status and new.status = 'collected' then
    if new.dispatched_at is distinct from old.dispatched_at then
      raise exception 'Dispatch timestamp is database-owned';
    end if;
    new.dispatched_at := statement_timestamp();
  elsif new.dispatched_at is distinct from old.dispatched_at then
    raise exception 'Dispatch timestamp cannot be changed outside collection transition';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_dispatch_timestamp() from public, anon, authenticated;
drop trigger if exists logistics_shipments_dispatch_timestamp on public.logistics_shipments;
drop trigger if exists logistics_shipments_dispatch_timestamp_guard on public.logistics_shipments;
create trigger logistics_shipments_dispatch_timestamp_guard
before insert or update on public.logistics_shipments
for each row execute function public.guard_logistics_dispatch_timestamp();

create or replace function public.guard_logistics_shipment_delete()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if exists (
    select 1 from public.logistics_tracking_events e
    where e.shipment_id = old.id and e.company_id = old.company_id and e.site_id = old.site_id
  ) or exists (
    select 1 from public.logistics_pod_signoffs p
    where p.shipment_id = old.id and p.company_id = old.company_id and p.site_id = old.site_id
  ) then
    raise exception 'Shipment has audit history and cannot be deleted; update its status instead';
  end if;
  raise exception 'Shipment records are retained for audit and cannot be deleted';
end;
$$;
revoke all on function public.guard_logistics_shipment_delete() from public, anon, authenticated;
drop trigger if exists logistics_shipments_delete_guard on public.logistics_shipments;
create trigger logistics_shipments_delete_guard
before delete on public.logistics_shipments
for each row execute function public.guard_logistics_shipment_delete();

create or replace function public.guard_logistics_tracking_event_insert()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $logistics_event_guard$
declare v_shipment_status text;
begin
  if new.event_type = 'scan' then
    if new.created_by is distinct from auth.uid() then
      raise exception 'Tracking scan must be attributed to the signed-in user';
    end if;
    if nullif(btrim(new.location), '') is null then
      raise exception 'A tracking scan location is required';
    end if;
    if length(btrim(new.location)) > 240 then
      raise exception 'Tracking scan location cannot exceed 240 characters';
    end if;
    if new.notes is not null and length(new.notes) > 2000 then
      raise exception 'Tracking scan notes are too long';
    end if;
    select s.status into v_shipment_status
    from public.logistics_shipments s
    where s.id = new.shipment_id
      and s.company_id = new.company_id
      and s.site_id = new.site_id
    for update;
    if not found or v_shipment_status is distinct from new.status
      or v_shipment_status in ('delivered','returned') then
      raise exception 'Tracking scan must match an active shipment at the same company and site';
    end if;
    new.event_at := statement_timestamp();
    return new;
  end if;
  if current_user <> 'postgres' then
    raise exception 'Shipment lifecycle events are system-generated';
  end if;
  return new;
end;
$logistics_event_guard$;
revoke all on function public.guard_logistics_tracking_event_insert() from public, anon, authenticated;
drop trigger if exists logistics_tracking_events_insert_guard on public.logistics_tracking_events;
create trigger logistics_tracking_events_insert_guard
before insert on public.logistics_tracking_events
for each row execute function public.guard_logistics_tracking_event_insert();

create or replace function public.guard_logistics_tracking_event_mutation()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
begin
  raise exception 'Tracking history is immutable; add a new scan instead';
end;
$$;
revoke all on function public.guard_logistics_tracking_event_mutation() from public, anon, authenticated;
drop trigger if exists logistics_tracking_events_immutable_guard on public.logistics_tracking_events;
create trigger logistics_tracking_events_immutable_guard
before update or delete on public.logistics_tracking_events
for each row execute function public.guard_logistics_tracking_event_mutation();

create or replace function public.guard_logistics_pod_signoff_mutation()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
begin
  raise exception 'Receiver proof-of-delivery signoffs are immutable';
end;
$$;
revoke all on function public.guard_logistics_pod_signoff_mutation() from public, anon, authenticated;
drop trigger if exists logistics_pod_signoffs_immutable_guard on public.logistics_pod_signoffs;
create trigger logistics_pod_signoffs_immutable_guard
before update or delete on public.logistics_pod_signoffs
for each row execute function public.guard_logistics_pod_signoff_mutation();

create or replace function public.guard_logistics_pod_signature_coordinates()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $$
declare
  v_stroke jsonb;
  v_point jsonb;
  v_x numeric;
  v_y numeric;
  v_points integer := 0;
  v_strokes integer;
begin
  if jsonb_typeof(new.signature_points) is distinct from 'array' then
    raise exception 'Signature coordinates must be an array';
  end if;
  v_strokes := jsonb_array_length(new.signature_points);
  if v_strokes < 1 or v_strokes > 12 then
    raise exception 'Signature must contain between 1 and 12 strokes';
  end if;
  for v_stroke in select value from jsonb_array_elements(new.signature_points) loop
    if jsonb_typeof(v_stroke) is distinct from 'array' or jsonb_array_length(v_stroke) < 2 then
      raise exception 'Each signature stroke must contain at least two points';
    end if;
    for v_point in select value from jsonb_array_elements(v_stroke) loop
      if jsonb_typeof(v_point) is distinct from 'object' or not (v_point ? 'x') or not (v_point ? 'y') then
        raise exception 'Signature point must include x and y coordinates';
      end if;
      begin
        v_x := (v_point->>'x')::numeric;
        v_y := (v_point->>'y')::numeric;
      exception when others then
        raise exception 'Signature coordinates must be numeric';
      end;
      if v_x is null or v_y is null
        or v_x in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
        or v_y in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
        or v_x < 0 or v_x > 1 or v_y < 0 or v_y > 1 then
        raise exception 'Signature coordinates must be finite values between 0 and 1';
      end if;
      v_points := v_points + 1;
      if v_points > 1000 then raise exception 'Signature contains too many points'; end if;
    end loop;
  end loop;
  if v_points < 3 then raise exception 'Signature is too short'; end if;
  return new;
end;
$$;
revoke all on function public.guard_logistics_pod_signature_coordinates() from public, anon, authenticated;
drop trigger if exists logistics_pod_signature_coordinates_guard on public.logistics_pod_signoffs;
create trigger logistics_pod_signature_coordinates_guard
before insert on public.logistics_pod_signoffs
for each row execute function public.guard_logistics_pod_signature_coordinates();

-- Serialize concurrent POD attempts and fail closed when a user's role is missing.
create or replace function private.record_logistics_pod_signoff_impl(
  p_shipment_id uuid,
  p_receiver_name text,
  p_signature_points jsonb,
  p_reference text default null,
  p_notes text default null,
  p_receiver_consent boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_user uuid := auth.uid();
  v_company uuid := public.auth_company();
  v_role text := public.auth_role();
  v_site uuid;
  v_status text;
  v_stroke jsonb;
  v_point jsonb;
  v_x numeric;
  v_y numeric;
  v_total_points integer := 0;
  v_strokes integer := 0;
  v_signoff_id uuid;
  v_signed_at timestamptz;
begin
  if v_user is null or v_company is null then raise exception 'Authentication required'; end if;
  if v_role is null or v_role not in ('owner','manager','technician','storeman') then
    raise exception 'You are not allowed to capture proof of delivery';
  end if;
  if p_receiver_consent is distinct from true then raise exception 'Receiver confirmation is required'; end if;
  if p_receiver_name is null or length(btrim(p_receiver_name)) < 2 or length(btrim(p_receiver_name)) > 160 then
    raise exception 'Enter the receiver full name';
  end if;
  if p_reference is not null and length(p_reference) > 200 then raise exception 'Delivery reference is too long'; end if;
  if p_notes is not null and length(p_notes) > 2000 then raise exception 'Delivery notes are too long'; end if;
  if p_signature_points is null or jsonb_typeof(p_signature_points) is distinct from 'array' then
    raise exception 'A receiver signature is required';
  end if;
  v_strokes := jsonb_array_length(p_signature_points);
  if v_strokes < 1 or v_strokes > 12 then raise exception 'Signature must contain between 1 and 12 strokes'; end if;
  for v_stroke in select value from jsonb_array_elements(p_signature_points) loop
    if jsonb_typeof(v_stroke) is distinct from 'array' or jsonb_array_length(v_stroke) < 2 then
      raise exception 'Each signature stroke must contain at least two points';
    end if;
    for v_point in select value from jsonb_array_elements(v_stroke) loop
      if jsonb_typeof(v_point) is distinct from 'object' or not (v_point ? 'x') or not (v_point ? 'y') then
        raise exception 'Signature point is invalid';
      end if;
      begin
        v_x := (v_point->>'x')::numeric;
        v_y := (v_point->>'y')::numeric;
      exception when others then
        raise exception 'Signature coordinates must be numeric';
      end;
      if v_x is null or v_y is null
        or v_x in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
        or v_y in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
        or v_x < 0 or v_x > 1 or v_y < 0 or v_y > 1 then
        raise exception 'Signature coordinates must be finite values between 0 and 1';
      end if;
      v_total_points := v_total_points + 1;
      if v_total_points > 1000 then raise exception 'Signature contains too many points'; end if;
    end loop;
  end loop;
  if v_total_points < 3 then raise exception 'Signature is too short'; end if;

  select s.site_id, s.status into v_site, v_status
  from public.logistics_shipments s
  where s.id = p_shipment_id and s.company_id = v_company
  for update;
  if not found then raise exception 'Consignment not found in this company'; end if;
  if not public.auth_site_ok(v_site) then raise exception 'You do not have access to this site'; end if;
  if v_status = 'delivered' then raise exception 'This consignment is already marked delivered'; end if;
  if v_status = 'returned' then raise exception 'A returned consignment cannot be marked delivered'; end if;
  if v_status is distinct from 'out_for_delivery' then
    raise exception 'Shipment must be out for delivery before proof of delivery can be captured';
  end if;

  insert into public.logistics_pod_signoffs(
    company_id, site_id, shipment_id, receiver_name, signature_points,
    receiver_consent, reference, notes, signed_by
  ) values (
    v_company, v_site, p_shipment_id, btrim(p_receiver_name), p_signature_points,
    true, nullif(btrim(p_reference), ''), nullif(btrim(p_notes), ''), v_user
  ) returning id, signed_at into v_signoff_id, v_signed_at;

  update public.logistics_shipments
  set status = 'delivered',
      delivered_at = v_signed_at,
      pod_recipient_name = btrim(p_receiver_name),
      pod_reference = nullif(btrim(p_reference), ''),
      pod_notes = nullif(btrim(p_notes), '')
  where id = p_shipment_id and company_id = v_company and site_id = v_site;

  return jsonb_build_object('signoff_id', v_signoff_id, 'signed_at', v_signed_at, 'status', 'delivered');
end;
$$;
revoke all on function private.record_logistics_pod_signoff_impl(uuid,text,jsonb,text,text,boolean) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.record_logistics_pod_signoff_impl(uuid,text,jsonb,text,text,boolean) to authenticated;

create or replace function public.record_logistics_pod_signoff(
  p_shipment_id uuid,
  p_receiver_name text,
  p_signature_points jsonb,
  p_reference text default null,
  p_notes text default null,
  p_receiver_consent boolean default false
) returns jsonb
language sql
security invoker
set search_path = pg_catalog, public, private
as $$
  select private.record_logistics_pod_signoff_impl(
    p_shipment_id, p_receiver_name, p_signature_points, p_reference, p_notes, p_receiver_consent
  );
$$;
revoke all on function public.record_logistics_pod_signoff(uuid,text,jsonb,text,text,boolean) from public, anon;
grant execute on function public.record_logistics_pod_signoff(uuid,text,jsonb,text,text,boolean) to authenticated;

commit;
