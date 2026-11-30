-- Transactional Fleet vehicle assignments with duplicate-booking protection and status synchronization.
begin;

create table if not exists public.fleet_vehicle_assignments (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies(id) on delete restrict,
  site_id uuid not null references public.sites(id) on delete restrict,
  vehicle_id uuid not null references public.vehicles(id) on delete restrict,
  assigned_user_id uuid not null references public.profiles(id) on delete restrict,
  assigned_by uuid not null references public.profiles(id) on delete restrict,
  assigned_at timestamptz not null default statement_timestamp(),
  released_at timestamptz,
  status text not null default 'active' check (status in ('active','released')),
  notes text,
  constraint fleet_vehicle_assignments_release_state_check
    check ((status='active' and released_at is null) or (status='released' and released_at is not null))
);

create unique index if not exists fleet_vehicle_assignments_one_active_vehicle_uidx
  on public.fleet_vehicle_assignments(vehicle_id) where status='active';
create unique index if not exists fleet_vehicle_assignments_one_active_driver_uidx
  on public.fleet_vehicle_assignments(assigned_user_id) where status='active';
create index if not exists fleet_vehicle_assignments_company_site_time_idx
  on public.fleet_vehicle_assignments(company_id,site_id,assigned_at desc);
create index if not exists fleet_vehicle_assignments_driver_history_idx
  on public.fleet_vehicle_assignments(assigned_user_id,assigned_at desc);

alter table public.fleet_vehicle_assignments enable row level security;
drop policy if exists fleet_vehicle_assignments_read on public.fleet_vehicle_assignments;
create policy fleet_vehicle_assignments_read on public.fleet_vehicle_assignments
for select to authenticated
using (company_id=(select public.auth_company()) and (select public.auth_site_ok(site_id)));

revoke all on table public.fleet_vehicle_assignments from public, anon, authenticated, service_role;
grant select on table public.fleet_vehicle_assignments to authenticated, service_role;

create or replace function public.validate_fleet_vehicle_assignment()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $fleet_validate$
declare
  v_site_company uuid;
  v_vehicle_company uuid;
  v_vehicle_site uuid;
  v_vehicle_status text;
  v_driver_company uuid;
  v_driver_active boolean;
begin
  select company_id into v_site_company from public.sites where id=new.site_id;
  if not found or v_site_company is distinct from new.company_id then
    raise exception 'Assignment site must belong to the same company';
  end if;
  if new.company_id is distinct from public.auth_company()
    or not public.auth_site_ok(new.site_id) then
    raise exception 'You do not have access to this assignment site';
  end if;
  select company_id,site_id,status into v_vehicle_company,v_vehicle_site,v_vehicle_status
  from public.vehicles where id=new.vehicle_id;
  if not found or v_vehicle_company is distinct from new.company_id or v_vehicle_site is distinct from new.site_id then
    raise exception 'Vehicle must belong to the same company and site as the assignment';
  end if;
  if tg_op='INSERT' then
    if new.status is distinct from 'active' or new.released_at is not null then
      raise exception 'New vehicle assignments must begin active';
    end if;
    if v_vehicle_status is distinct from 'available' then
      raise exception 'Vehicle is not available for assignment';
    end if;
    if new.assigned_by is distinct from auth.uid() then
      raise exception 'Assignment must be attributed to the signed-in manager';
    end if;
    select company_id,active into v_driver_company,v_driver_active
    from public.profiles where id=new.assigned_user_id;
    if not found or v_driver_company is distinct from new.company_id or v_driver_active is distinct from true then
      raise exception 'Assigned user must be an active member of this company';
    end if;
    if not exists (
      select 1 from public.user_sites us
      where us.user_id=new.assigned_user_id
        and us.site_id=new.site_id
        and us.company_id=new.company_id
    ) then
      raise exception 'Assigned user must have access to this site';
    end if;
    new.assigned_at := statement_timestamp();
  else
    if new.status is distinct from 'released' or new.released_at is null then
      raise exception 'An active assignment can only be released';
    end if;
  end if;
  if new.notes is not null and length(new.notes)>2000 then
    raise exception 'Assignment notes cannot exceed 2000 characters';
  end if;
  return new;
end;
$fleet_validate$;
revoke all on function public.validate_fleet_vehicle_assignment() from public, anon, authenticated, service_role;

create or replace function public.guard_fleet_vehicle_assignment_mutation()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $fleet_mutation$
begin
  if tg_op='DELETE' then
    raise exception 'Fleet assignment history is retained and cannot be deleted';
  end if;
  if new.id is distinct from old.id
    or new.company_id is distinct from old.company_id
    or new.site_id is distinct from old.site_id
    or new.vehicle_id is distinct from old.vehicle_id
    or new.assigned_user_id is distinct from old.assigned_user_id
    or new.assigned_by is distinct from old.assigned_by
    or new.assigned_at is distinct from old.assigned_at then
    raise exception 'Vehicle assignment identity and ownership are immutable';
  end if;
  if old.status is distinct from 'active' or new.status is distinct from 'released' then
    raise exception 'Only an active assignment can be released';
  end if;
  new.released_at := statement_timestamp();
  if new.notes is not null and length(new.notes)>2000 then
    raise exception 'Assignment notes cannot exceed 2000 characters';
  end if;
  return new;
end;
$fleet_mutation$;
revoke all on function public.guard_fleet_vehicle_assignment_mutation() from public, anon, authenticated, service_role;

create or replace function public.sync_fleet_vehicle_assignment_status()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $fleet_sync$
declare v_updated integer;
begin
  if tg_op='INSERT' and new.status='active' then
    update public.vehicles
    set status='in_use'
    where id=new.vehicle_id and company_id=new.company_id and site_id=new.site_id and status='available';
    get diagnostics v_updated = row_count;
    if v_updated<>1 then raise exception 'Vehicle is no longer available; assignment was not created'; end if;
  elsif tg_op='UPDATE' and old.status='active' and new.status='released' then
    update public.vehicles
    set status='available'
    where id=new.vehicle_id and company_id=new.company_id and site_id=new.site_id and status='in_use';
    get diagnostics v_updated = row_count;
    if v_updated<>1 then raise exception 'Vehicle status could not be returned to Available'; end if;
  end if;
  return new;
end;
$fleet_sync$;
revoke all on function public.sync_fleet_vehicle_assignment_status() from public, anon, authenticated, service_role;

create or replace function public.guard_fleet_vehicle_status()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $fleet_vehicle_status$
declare v_has_active_assignment boolean;
begin
  if tg_op='UPDATE'
    and (new.company_id is distinct from old.company_id or new.site_id is distinct from old.site_id)
    and exists (
      select 1 from public.fleet_vehicle_assignments a
      where a.vehicle_id=old.id
        and a.company_id=old.company_id
        and a.site_id=old.site_id
        and a.status='active'
    ) then
    raise exception 'Release the active vehicle assignment before moving this vehicle to another company or site';
  end if;
  select exists (
    select 1 from public.fleet_vehicle_assignments a
    where a.vehicle_id=new.id
      and a.company_id=new.company_id
      and a.site_id=new.site_id
      and a.status='active'
  ) into v_has_active_assignment;
  if new.status='in_use' and not v_has_active_assignment then
    raise exception 'A vehicle can only be marked In use through an active assignment';
  end if;
  if v_has_active_assignment and new.status is distinct from 'in_use' then
    raise exception 'Release the active vehicle assignment before changing vehicle status';
  end if;
  return new;
end;
$fleet_vehicle_status$;
revoke all on function public.guard_fleet_vehicle_status() from public, anon, authenticated, service_role;

drop trigger if exists fleet_vehicle_assignments_validate on public.fleet_vehicle_assignments;
create trigger fleet_vehicle_assignments_validate
before insert or update on public.fleet_vehicle_assignments
for each row execute function public.validate_fleet_vehicle_assignment();

drop trigger if exists fleet_vehicle_assignments_mutation_guard on public.fleet_vehicle_assignments;
create trigger fleet_vehicle_assignments_mutation_guard
before update or delete on public.fleet_vehicle_assignments
for each row execute function public.guard_fleet_vehicle_assignment_mutation();

drop trigger if exists fleet_vehicle_assignments_status_sync on public.fleet_vehicle_assignments;
create trigger fleet_vehicle_assignments_status_sync
after insert or update of status on public.fleet_vehicle_assignments
for each row execute function public.sync_fleet_vehicle_assignment_status();

drop trigger if exists vehicles_assignment_status_guard on public.vehicles;
create trigger vehicles_assignment_status_guard
before insert or update of status on public.vehicles
for each row execute function public.guard_fleet_vehicle_status();
drop trigger if exists vehicles_assignment_identity_guard on public.vehicles;
create trigger vehicles_assignment_identity_guard
before update of company_id,site_id on public.vehicles
for each row execute function public.guard_fleet_vehicle_status();

create or replace function public.assign_fleet_vehicle(
  p_vehicle_id uuid,
  p_assigned_user_id uuid,
  p_notes text default null
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $fleet_assign$
declare
  v_user uuid := auth.uid();
  v_company uuid := public.auth_company();
  v_role text := public.auth_role();
  v_site uuid;
  v_status text;
  v_driver_company uuid;
  v_driver_active boolean;
  v_assignment_id uuid;
begin
  if v_user is null or v_company is null then raise exception 'Authentication required'; end if;
  if v_role is null or v_role not in ('owner','manager') then
    raise exception 'Only an owner or manager may assign fleet vehicles';
  end if;
  if p_vehicle_id is null or p_assigned_user_id is null then
    raise exception 'Choose both a vehicle and an assigned user';
  end if;
  if p_notes is not null and length(p_notes)>2000 then
    raise exception 'Assignment notes cannot exceed 2000 characters';
  end if;
  select site_id,status into v_site,v_status
  from public.vehicles
  where id=p_vehicle_id and company_id=v_company
  for update;
  if not found then raise exception 'Vehicle not found in this company'; end if;
  if v_site is null or not public.auth_site_ok(v_site) then
    raise exception 'You do not have access to this vehicle site';
  end if;
  if v_status is distinct from 'available' then
    raise exception 'Vehicle is not available for assignment';
  end if;
  select company_id,active into v_driver_company,v_driver_active
  from public.profiles where id=p_assigned_user_id;
  if not found or v_driver_company is distinct from v_company or v_driver_active is distinct from true then
    raise exception 'Assigned user must be an active member of this company';
  end if;
  if not exists (
    select 1 from public.user_sites us
    where us.user_id=p_assigned_user_id and us.site_id=v_site and us.company_id=v_company
  ) then
    raise exception 'Assigned user must have access to this site';
  end if;
  insert into public.fleet_vehicle_assignments(
    company_id,site_id,vehicle_id,assigned_user_id,assigned_by,status,notes
  ) values (
    v_company,v_site,p_vehicle_id,p_assigned_user_id,v_user,'active',nullif(btrim(p_notes),'')
  ) returning id into v_assignment_id;
  return v_assignment_id;
end;
$fleet_assign$;
revoke all on function public.assign_fleet_vehicle(uuid,uuid,text) from public, anon;
grant execute on function public.assign_fleet_vehicle(uuid,uuid,text) to authenticated;

create or replace function public.release_fleet_vehicle_assignment(
  p_assignment_id uuid,
  p_notes text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $fleet_release$
declare
  v_user uuid := auth.uid();
  v_company uuid := public.auth_company();
  v_role text := public.auth_role();
  v_site uuid;
  v_vehicle uuid;
  v_status text;
  v_vehicle_status text;
  v_released_at timestamptz;
  v_notes text;
begin
  if v_user is null or v_company is null then raise exception 'Authentication required'; end if;
  if v_role is null or v_role not in ('owner','manager') then
    raise exception 'Only an owner or manager may release fleet vehicles';
  end if;
  if p_assignment_id is null then raise exception 'Choose an assignment to release'; end if;
  if p_notes is not null and length(p_notes)>2000 then
    raise exception 'Release notes cannot exceed 2000 characters';
  end if;
  -- Lock order is vehicle first, then assignment, matching assign_fleet_vehicle and avoiding release/rebook deadlocks.
  select vehicle_id,site_id,status,notes into v_vehicle,v_site,v_status,v_notes
  from public.fleet_vehicle_assignments
  where id=p_assignment_id and company_id=v_company;
  if not found then raise exception 'Assignment not found in this company'; end if;
  if not public.auth_site_ok(v_site) then raise exception 'You do not have access to this assignment site'; end if;
  if v_status is distinct from 'active' then raise exception 'This vehicle assignment is already closed'; end if;
  select status into v_vehicle_status
  from public.vehicles
  where id=v_vehicle and company_id=v_company and site_id=v_site
  for update;
  if not found or v_vehicle_status is distinct from 'in_use' then
    raise exception 'Vehicle is not in use for this active assignment';
  end if;
  select status into v_status
  from public.fleet_vehicle_assignments
  where id=p_assignment_id and company_id=v_company
  for update;
  if not found or v_status is distinct from 'active' then
    raise exception 'This vehicle assignment is already closed';
  end if;
  update public.fleet_vehicle_assignments
  set status='released',
      notes=case when nullif(btrim(p_notes),'') is null then notes
                 else concat_ws(E'\n',notes,'Release: '||btrim(p_notes)) end
  where id=p_assignment_id and company_id=v_company and status='active'
  returning released_at,notes into v_released_at,v_notes;
  if not found then raise exception 'Assignment was already released'; end if;
  return jsonb_build_object(
    'assignment_id',p_assignment_id,
    'vehicle_id',v_vehicle,
    'status','released',
    'released_at',v_released_at,
    'notes',v_notes
  );
end;
$fleet_release$;
revoke all on function public.release_fleet_vehicle_assignment(uuid,text) from public, anon;
grant execute on function public.release_fleet_vehicle_assignment(uuid,text) to authenticated;

comment on table public.fleet_vehicle_assignments is
  'Company/site-scoped vehicle assignment history. Active vehicle and driver assignments are unique; changes are made through guarded RPCs.';
comment on function public.assign_fleet_vehicle(uuid,uuid,text) is
  'Atomically assigns one available vehicle to one active site-authorized company user.';
comment on function public.release_fleet_vehicle_assignment(uuid,text) is
  'Releases an active vehicle assignment and synchronizes the vehicle status to Available.';

notify pgrst, 'reload schema';
commit;
