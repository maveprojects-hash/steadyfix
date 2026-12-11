# Andy monitoring runtime activation

The production runtime is intentionally inactive until the release owner completes staging acceptance.

## Current disposable sandbox status (2026-12-11)

- The Andy foundation, private monitoring API, and RPC ACL-hardening migrations have been applied to the isolated `STEADYFIX Andy Operations Sandbox` project only.
- The `andy-monitor` Edge Function is deployed there with platform JWT verification enabled.
- The custom `ANDY_MONITOR_TRIGGER_SECRET` and GitHub Actions repository secrets have not been provisioned; the endpoint therefore fails closed and the five-minute heartbeat is not active.
- A rollback-only service-role RPC probe succeeded. ACL verification confirms `anon`, `authenticated`, and the worker placeholder cannot execute either monitoring RPC; only `service_role` can.
- No production project, migration, secret, function, or schedule has been changed.
- Hardened the disposable sandbox's empty fixture tables `public.companies` and `public.sites`: RLS is enabled, all table privileges are revoked from `anon` and `authenticated`, and no client policies are defined. `service_role` retains its required fixture access. The two simple JWT-claim helper functions now pin `search_path = pg_catalog`; they are not `SECURITY DEFINER` functions. The advisor may report an informational RLS-enabled/no-policy notice for these intentionally closed fixture tables and the private registry.



## Components

- `supabase/functions/andy-monitor/index.ts` is the authenticated server-side endpoint.
- `202612100004_andy_monitor_private_api.sql` creates narrowly validated database RPCs.
- `202612110002_andy_monitor_private_api_acl_hardening.sql` removes legacy direct-worker grants and enforces the final RPC execution ACL after ownership transfer.
- `.github/workflows/andy-monitor.yml` invokes the endpoint every five minutes after the workflow reaches the default branch.
- The GitHub workflow holds only the public/anon API key and a dedicated trigger secret. It must never hold the Supabase service-role key.
- The Edge Function uses the project-managed `SUPABASE_SERVICE_ROLE_KEY` only on the server side.

## Staging activation sequence

1. Apply the Andy foundation and private RPC migrations to a disposable staging project.
2. Deploy the `andy-monitor` Edge Function.
3. Generate a high-entropy random trigger secret in the organization's approved secret manager.
4. Set `ANDY_MONITOR_TRIGGER_SECRET` as an Edge Function secret and as a GitHub Actions repository secret. Do not paste it into source control, issues, pull requests, or chat.
5. Configure GitHub Actions repository secrets:
   - `SUPABASE_URL`
   - `SUPABASE_ANON_KEY`
   - `ANDY_MONITOR_TRIGGER_SECRET`
6. Manually dispatch the workflow and verify a successful invocation plus the resulting platform check rows.
7. Verify unauthenticated calls, invalid trigger secrets, tenant roles, and the worker placeholder cannot execute the monitoring RPCs.
8. Confirm the five-minute scheduled heartbeat and alerting/retention policy before production release.

## Deliberate current limits

- Database connectivity is probed through a read-only query against the monitoring table.
- Document delivery is recorded as `unknown`, never `healthy`, until a provider-accepted email and received PDF attachment probe is implemented.
- A failed database probe returns a degraded HTTP response; it does not fabricate a successful observation.
- This foundation does not auto-resolve incidents, mutate customer records, change permissions, send payments, or deploy code.
- No migration, Edge Function deployment, secret provisioning, or production activation is performed by this change.
