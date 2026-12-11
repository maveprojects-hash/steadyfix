# Andy monitoring runtime activation

This runtime is intentionally inactive until the release owner completes staging acceptance.

## Components

- `supabase/functions/andy-monitor/index.ts` is the authenticated server-side endpoint.
- `202612100004_andy_monitor_private_api.sql` creates narrowly validated database RPCs.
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
