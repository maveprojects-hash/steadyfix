-- Remove prototype direct-worker paths and enforce the final RPC ACL.
-- This is safe both on a fresh staging project and on the disposable sandbox
-- that previously hosted the direct-worker permission prototype.

begin;

-- Run ACL changes as the function owner. The managed postgres role is not
-- SUPERUSER, so it receives temporary membership only for this transaction.
grant andy_monitor_writer to postgres;
set local role andy_monitor_writer;
revoke all on function public.andy_record_monitor_check(text, text, text)
  from public, anon, authenticated;
revoke all on function public.andy_record_monitor_incident(text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.andy_record_monitor_check(text, text, text) to service_role;
grant execute on function public.andy_record_monitor_incident(text, text, text, text, text) to service_role;
reset role;
revoke andy_monitor_writer from postgres;

-- The direct database worker was abandoned in favor of the authenticated API.
-- Keep the NOLOGIN placeholder, but remove its old direct table and policy path.
revoke all on public.andy_monitor_checks from andy_monitor_worker;
revoke all on public.andy_incidents from andy_monitor_worker;
revoke all on public.andy_incident_events from andy_monitor_worker;
DO $prototype_registry$
BEGIN
  IF to_regclass('public.andy_monitor_check_registry') IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON public.andy_monitor_check_registry FROM andy_monitor_worker';
    EXECUTE 'DROP POLICY IF EXISTS andy_worker_registry_read ON public.andy_monitor_check_registry';
  END IF;
END
$prototype_registry$;

drop policy if exists andy_worker_checks_insert on public.andy_monitor_checks;
drop policy if exists andy_worker_incidents_insert on public.andy_incidents;
drop policy if exists andy_worker_incidents_repeat_select on public.andy_incidents;
drop policy if exists andy_worker_incidents_repeat_update on public.andy_incidents;
drop policy if exists andy_worker_events_insert on public.andy_incident_events;

-- No operator role needs to assume the inert worker identity.
revoke andy_monitor_worker from postgres;

commit;
