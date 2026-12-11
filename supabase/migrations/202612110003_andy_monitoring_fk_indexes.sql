-- Andy monitoring foreign-key indexes and safe duplicate-key cleanup.
-- Additive performance hardening; no row or permission changes.

begin;

create index if not exists sites_company_id_idx
  on public.sites (company_id);

create index if not exists andy_monitor_checks_company_id_idx
  on public.andy_monitor_checks (company_id);
create index if not exists andy_monitor_checks_site_company_idx
  on public.andy_monitor_checks (site_id, company_id);

create index if not exists andy_incidents_company_id_idx
  on public.andy_incidents (company_id);
create index if not exists andy_incidents_site_company_idx
  on public.andy_incidents (site_id, company_id);
create index if not exists andy_incidents_acknowledged_by_idx
  on public.andy_incidents (acknowledged_by);
create index if not exists andy_incidents_resolved_by_idx
  on public.andy_incidents (resolved_by);

create index if not exists andy_incident_events_actor_user_id_idx
  on public.andy_incident_events (actor_user_id);

-- If the site composite unique constraint already owns the canonical key,
-- remove only our redundant standalone duplicate index. Never drop a
-- constraint-backed index or proceed without proving the equivalent key.
do $andy_duplicate_site_index$
declare
  constraint_index oid;
  duplicate_index oid;
begin
  select c.conindid into constraint_index
  from pg_constraint c
  where c.conrelid = 'public.sites'::regclass
    and c.contype = 'u'
    and (
      select array_agg(a.attname order by k.ordinality)
      from unnest(c.conkey) with ordinality as k(attnum, ordinality)
      join pg_attribute a
        on a.attrelid = c.conrelid and a.attnum = k.attnum
    ) = array['id','company_id']::name[]
  limit 1;

  select i.indexrelid into duplicate_index
  from pg_index i
  join pg_class idx on idx.oid = i.indexrelid
  where i.indrelid = 'public.sites'::regclass
    and idx.relname = 'sites_id_company_id_uidx'
    and i.indisunique
    and i.indisvalid
    and i.indpred is null
    and i.indexprs is null
    and i.indnkeyatts = 2
    and i.indkey[0] = (select attnum from pg_attribute where attrelid='public.sites'::regclass and attname='id' and not attisdropped)
    and i.indkey[1] = (select attnum from pg_attribute where attrelid='public.sites'::regclass and attname='company_id' and not attisdropped);

  if constraint_index is not null and duplicate_index is not null
     and constraint_index <> duplicate_index then
    execute 'drop index public.sites_id_company_id_uidx';
  end if;
end
$andy_duplicate_site_index$;

commit;
