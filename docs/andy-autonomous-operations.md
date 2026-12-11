# Andy Autonomous Operations — Foundation and Safety Contract

Status: design baseline for implementation. This document does not claim monitoring or autonomous actions are deployed.

## Objective
Andy is the STEADYFIX operational assistant across the web application and connected desktop client. Monitoring must become dependable and observable before automated remediation is enabled.

## Operating modes
1. **Observe (default):** collect health signals, correlate incidents, and notify authorized operators. No writes to customer business records.
2. **Recommend:** propose remediation with evidence, impact, risk, and rollback plan. A human approves execution.
3. **Bounded automation:** execute only explicitly allowlisted, reversible, idempotent actions under a versioned policy. Opt-in and immediately disableable.
4. **Restricted operations:** security policy/grant changes, identity/session actions, customer data edits/deletes, billing/refunds, schema changes, secrets, and production releases require authorized human approval and normal release controls.

## Monitoring domains
- Web/API availability and latency.
- Supabase project health, database/API errors, RLS/advisor findings, and migration drift.
- Edge Function failures, error rates, and latency.
- Authentication/authorization anomalies using privacy-preserving metadata.
- Scheduled/background job freshness, retries, and dead-letter state.
- Quotes, invoices, document delivery, and payment workflow health (metadata/status only).
- Storage/backup signals where verifiable status is exposed.
- Desktop heartbeat, authenticated build/version, last-seen time, and compatibility.

Each check records source, scope, timestamps, result, freshness, and sanitized evidence reference. Missing, stale, or inaccessible telemetry is **unknown/degraded**, never healthy.

## Incident lifecycle
Each incident has a stable deduplication fingerprint, severity, affected service, company/site scope where applicable, first/last observed times, evidence references, status, responder, acknowledgement/escalation history, and resolution record. Preserve append-only event history. Redact secrets, tokens, message bodies, and unnecessary customer content.

Critical platform incidents notify platform operators. Tenant incidents notify only authorized members of that company/site. Platform-wide data is never exposed to tenant users.

## Authorization boundaries
- Derive actor, company, site, and role from verified server-side identity and trusted membership records.
- Never authorize from browser-provided company/site IDs, user-editable metadata, or assistant-generated claims.
- Keep platform operator privileges separate from company roles.
- Enforce company/site isolation in database policies and server functions; add cross-tenant negative tests.
- Desktop is a telemetry endpoint, not a privileged command executor.

## Autonomous action contract
Every action declares stable action ID, allowlist policy/version, required role, scope, risk class, preconditions, idempotency key, timeout, bounded retries, dry-run result, expected side effects, audit fields, and compensation/rollback strategy.

Initial candidates only after verification: retry a known idempotent background task; refresh a derived cache; rerun a safe read-only diagnostic. No arbitrary SQL, shell, browser automation, command execution, customer record mutation, access change, payment action, or production deployment.

Use rate limits, concurrency locks, circuit breakers, operator-visible kill switch, and escalation on uncertainty. Kill switch stops automated writes while read-only monitoring and alert delivery continue.

## Web and desktop architecture
Use one server-side monitoring/control plane and one policy/audit model. Web and desktop consume scoped status through authenticated APIs. Desktop heartbeats must be authenticated, versioned, replay-resistant, and limited to telemetry. Never ship service-role credentials or privileged secrets to clients.

## Phased delivery and release gates
### Phase 0 — inventory
Map Andy/iAssistant entry points, Edge Functions, database policies, notifications, desktop heartbeat/update mechanisms, scheduled jobs, authoritative platform-operator identity, and each data source's freshness/retention guarantees.

### Phase 1 — read-only monitoring
Add server-side check registry and scheduled/event-driven execution; check history, incident deduplication/severity, notification delivery, and Andy operations view. Verify alert routing and tenant isolation with test tenants.

### Phase 2 — recommendations and approvals
Add remediation proposals, approval records, policy versioning, dry-run/rollback metadata, and full audit history.

### Phase 3 — bounded automation
Enable individually reviewed low-risk actions. Test duplicate delivery, retries, races, timeouts, partial failure, and kill-switch behavior. High-impact operations remain approval-gated.

## Acceptance gates
- Simulated critical event creates one deduplicated incident and reaches the correct operator.
- Tenant cannot read another tenant's checks, incidents, evidence, or action history.
- Platform-only telemetry is inaccessible to company users.
- Stale/missing telemetry cannot display green.
- Retries/concurrent events cannot duplicate actions or notifications beyond policy.
- Unauthorized/high-impact actions are denied and escalated.
- Kill switch halts automated writes while monitoring continues.
- Logs contain no secrets or unnecessary customer content.
- Unit, integration, PostgreSQL/RLS, Edge Function, browser/mobile, and desktop tests pass.
- Staging acceptance and explicit release approval precede production deployment.

## Known audit leads
Initial production review reported public-executable SECURITY DEFINER functions `agent_sync`, `ingest_position`, and `ingest_reading`, plus disabled leaked-password protection. These are audit leads, not proof of exploitability. Trace intended callers, inspect function bodies and auth configuration, test impact, then propose narrow fixes. Do not change production grants or auth settings as part of this foundation.

## Phase 0 inventory findings — 2026-12-10

The following items were verified against the active Supabase project and repository source. These are implementation facts, not claims that monitoring is deployed.

### Existing application and notification surfaces
- The authenticated CMMS application is served from `maintdesk_app.html`; its AI panel is already named Andy and calls the `smart-endpoint` Edge Function.
- The existing header notification centre is wired through `communication.js` and `company-live-sync.js`.
- The current `public.notifications` table is company- and site-scoped but also requires a `user_id`. Current SELECT and UPDATE policies restrict rows to the signed-in user, matching the existing per-user bell. It is therefore not a company-wide incident feed. Andy incidents must use a separate, explicitly scoped incident stream or a carefully designed fan-out into each authorized user's existing notification rows; do not weaken the current notification policies.
- The web app is also the desktop app's main content: Electron loads `https://steadyfixcmms.com/maintdesk_login.html` and then the same authenticated web app. A shared web operations view can therefore serve both clients, while desktop-specific health signals must be reported separately.

### Existing desktop telemetry
- `steadyfix-desktop/main.js` runs an Electron tray application and starts the local network scanner when a site agent key is configured.
- `steadyfix-desktop/gateway.js` scans the local subnet and sends device inventory to the Supabase RPC `agent_sync` every two minutes using a site agent key.
- The desktop client does not currently expose a separate authenticated application-version/heartbeat contract to the operations control plane. Add that only after a server-side, replay-resistant credential design is agreed; never treat the site agent key as authority to execute commands on the desktop.

### Existing assistant behavior
- `smart-endpoint` already has an `attention_summary` tool for operational counts and scopes normal record lookups by the authenticated company and selected site.
- This is an on-demand assistant summary, not a scheduled monitor: it does not by itself establish check freshness, incident deduplication, escalation, or durable incident history.
- `smart-endpoint` currently has `verify_jwt=false`; inspect its complete request-authentication path and verify every caller before changing this setting. Do not infer that the public endpoint is safe or unsafe from the flag alone.

### Verified security review leads
- The active project is `wqggnimaglsikdusbvuh` in `eu-central-1`.
- Supabase's security advisor reported three public-executable SECURITY DEFINER device functions: `agent_sync`, `ingest_position`, and `ingest_reading`. Direct ACL inspection confirmed `anon` and `authenticated` EXECUTE grants on these three functions. The advisor also reported 18 authenticated-executable SECURITY DEFINER functions, including `admin_activity`, `auth_company`, and `auth_role`.
- The same advisor reported leaked-password protection disabled, and two RLS-enabled tables without policies: `paypal_events` and `wa_messages`.
- These findings require function-body and caller-path review. In particular, device ingestion may intentionally use a site agent key. Do not revoke grants, alter auth settings, or change RLS policies until replacement access paths and regression tests exist.
- The current `notifications` RLS policies explicitly bind both `auth.uid()` and `auth_company()`, with site membership validation. Preserve this boundary.

### Required implementation sequence for this section
1. Locate and test the authoritative platform-operator identity and the exact admin read paths; do not trust a client-side `is_admin` flag by itself.
2. Add append-only monitoring check history and incident/event records with platform-vs-tenant scope, deterministic fingerprints, status transitions, retention, and strict RLS.
3. Add a server-side scheduled monitor with freshness semantics, bounded timeouts, deduplication, and a kill switch. Missing telemetry is unknown/degraded, never healthy.
4. Route platform incidents to platform operators and tenant incidents only to authorized company/site recipients. Keep the existing per-user bell policies intact.
5. Add the Andy operations view in the shared web app, then browser/mobile acceptance tests. Because Electron loads the same app, verify the same view in the desktop shell.
6. Add desktop heartbeat only with a dedicated authenticated telemetry contract and tests; keep the network scanner's existing site-key flow separate.
7. Run staging tests for cross-company isolation, alert fan-out, duplicate events, stale checks, retry storms, and kill-switch behavior. Only then request release approval.


## Phase 1A — incident data foundation (branch implementation)

The feature branch now contains an additive PostgreSQL migration, `202612100001_andy_operations_monitoring_foundation.sql`, and a PostgreSQL regression script, `tests/test_andy_monitoring_foundation.sh`. The existing CMMS quality workflow runs that regression against its disposable PostgreSQL service.

The migration introduces:
- `andy_monitor_checks`: timestamped observations with explicit healthy/degraded/failed/unknown states, duration/freshness fields, sanitized evidence references, and scoped metadata.
- `andy_incidents`: platform- or tenant-scoped incident records, severity and lifecycle state, plus a NULL-safe unique fingerprint index for deterministic deduplication.
- `andy_incident_events`: append-only lifecycle history with actor, timestamp, summary and evidence reference.

Tenant API access is read-only and limited by the authenticated company and site membership helpers. Platform-scope rows have no authenticated-user read policy. Writes are reserved for the trusted service role; tenant users cannot insert, update or delete monitor data. Incident event UPDATE/DELETE/TRUNCATE are explicitly revoked from API roles. Existing per-user `notifications` policies are unchanged.

The regression fixture checks that service-side ingestion can create platform and tenant incidents, Tenant A cannot see Tenant B or platform incidents, tenant users cannot forge incidents or alter event history, and duplicate fingerprints are rejected. GitHub Actions run #1932 completed successfully for the preceding implementation commit. All 17 substantive quality/test steps completed successfully, including the Andy monitoring tenant-isolation regression. The follow-up site/company composite foreign-key guard and its new negative regression test were added afterward and require their own CI run.

### Still required before Phase 1 is complete
- Verify and document the authoritative platform-operator identity; no client-side flag is sufficient.
- Add trusted incident ingestion/deduplication and check execution with timeouts, freshness evaluation and bounded retries.
- Add a scheduler/trigger mechanism, alert delivery and escalation, and an operator kill switch.
- Add authenticated operations UI and desktop-shell acceptance.
- Add delivery/retry/concurrency and cross-company/site negative tests.
- Stage and obtain explicit production release approval. No migration has been applied to production.


### Phase 1A integrity hardening — 2026-12-10

The monitoring migration now adds a composite foreign-key relationship from each monitor-check/incident `(site_id, company_id)` pair to `sites(id, company_id)`. This makes cross-company site pairing impossible at the database layer, including for service-side writes. The regression script now attempts a Tenant A incident using Tenant B's site and requires PostgreSQL to reject it. This follow-up change is not yet covered by the successful #1932 run; its new CI run must pass before Phase 1A is considered accepted. Production remains untouched.


### Phase 0 authorization verification — 2026-12-10

Read-only inspection of the active production database verified the current platform-admin signal and its limits:

- `public.profiles` contains a non-null `is_admin` boolean alongside the company-scoped role.
- The only current `profiles` RLS policy is SELECT for rows where `company_id = auth_company()`. There are no authenticated INSERT or UPDATE policies. Although the authenticated database role has table-level DML grants, RLS does not authorize those writes. A normal signed-in company user therefore cannot promote their own profile through the ordinary table API.
- `public.admin_activity()` is SECURITY DEFINER, checks `profiles.id = auth.uid()` and `is_admin = true` inside the database, and is executable by authenticated users. This is an existing trusted database-side check, not a browser-supplied flag.
- The function returns broad platform analytics and recent WhatsApp message content. It must not be reused by Andy's monitoring UI or endpoint. A dedicated least-privilege operator check/read endpoint is required.
- The profile table has a company-scoped SELECT policy, so the existence of `is_admin` does not justify exposing cross-company profile data to tenants. Platform incidents remain service-side only in the current monitoring migration.

Implementation boundary: use the verified user from `auth.getUser()`, then perform a server-side database check of that user's active profile and `is_admin` status for every platform-operator request. Never accept an `is_admin`, company, or role assertion from the browser. Keep the operator check separate from company owner/manager permissions. Before enabling operator reads, separately audit every trusted path that can set or clear `profiles.is_admin` (service-role/admin workflows and database-side routines) and test that ordinary authenticated users cannot change it. Do not change production grants or profile policies as part of this documentation step.

The production `smart-endpoint` function currently has `verify_jwt=false`, but its request handler explicitly requires an Authorization header and calls `auth.getUser()` before continuing. Do not change this setting until all callers are traced and the dedicated operator endpoint has its own authentication tests.

### CI acceptance update — 2026-12-10

The corrected migration-order and site/company composite foreign-key changes were verified by GitHub Actions run #1939 on commit `84e98b82dad4f6ee0c9fa3db887b0f3ea0e34b41`. The run completed successfully, including the Andy PostgreSQL tenant-isolation regression. This supersedes the earlier note that the composite foreign-key regression was still awaiting CI. The feature remains on draft PR #128; no merge, production migration, or deployment has occurred.


Additional admin-path review:
- The live database also contains `support_inbox()` and `support_reply(uuid,text,text)`. Both are SECURITY DEFINER functions executable by authenticated users and both independently check the caller's `profiles.is_admin` flag. `support_reply` updates support-ticket replies/status, so it is a privileged write path and must remain separate from read-only monitoring.
- A read-only scan of non-system function definitions found these three current functions referencing `is_admin`: `admin_activity`, `support_inbox`, and `support_reply`. This is not proof that no external trusted provisioning path exists; the service-role/admin process that assigns or revokes `is_admin` still needs a separate audit.
- The profile table has a live-change broadcast trigger, but no profile trigger that assigns `is_admin` was found. The authenticated RLS policy remains SELECT-only.

Therefore `profiles.is_admin` is a verified database-side authorization predicate used by existing admin RPCs, but the full lifecycle/authority for granting that flag is not yet fully established. Treat it as the candidate operator identity source, not permission to ship an operator console until the trusted provisioning path is audited and an isolated read-only endpoint is covered by negative tests.


## Phase 0 authorization lifecycle audit — 2026-12-10

Read-only inspection of the live database and the repository's current main branch found:

- `profiles.is_admin` is checked server-side by the existing `admin_activity()`, `support_inbox()`, and `support_reply()` SECURITY DEFINER routines. These routines do not establish who is entitled to receive the flag; they only consume it as an authorization predicate.
- The live `profiles` RLS policy grants authenticated users same-company SELECT only. No authenticated INSERT or UPDATE policy was found. Authenticated table grants exist, but RLS currently prevents normal authenticated clients from changing profile rows through the table API.
- The only live trigger on `profiles` is a broadcast trigger; it does not assign administrator status.
- The inspected profile-creation RPCs, `signup_company()` and `accept_invite()`, create ordinary company profiles and omit `is_admin`. The routine inventory found no public/private database function that writes or assigns `is_admin`.
- The database grants `service_role` profile DML privileges. Out-of-band service-role operations, dashboard changes, deployment/provisioning automation, and any external identity-management process are not fully evidenced by the database schema or repository scan. Therefore the trusted grant/revoke lifecycle for platform administrator status remains **unverified**.
- Do not treat a browser-supplied `is_admin` value, a company owner/manager role, or a successful company-authenticated request as platform-operator authorization. Do not expose a platform operator console or endpoint until the privileged provisioning path is independently verified and covered by negative tests.
- Existing support routines are privileged business workflows and must not be reused as Andy's monitor API. In particular, `admin_activity()` returns broad platform analytics and recent WhatsApp message content; `support_inbox()` returns customer support contact/message data; `support_reply()` changes support-ticket state.
- The active `smart-endpoint` Edge Function is configured with `verify_jwt=false`, but its handler currently performs its own Supabase Auth user validation. Do not weaken or repurpose that path. A future operator endpoint must validate the bearer token with Auth, resolve the authenticated user ID server-side, check the trusted platform-operator source, fail closed, and return only the minimal monitoring fields needed.

**Decision:** pause operator-console/endpoint implementation at the identity boundary. Continue with non-privileged monitoring plumbing and test design only. First establish and document the authoritative platform-admin provisioning mechanism (including who can grant/revoke, how it is audited, and how access is removed). No live data, grants, policies, functions, secrets, or Edge Function settings were changed during this audit.


### Additional privilege/default review — 2026-12-10

A further read-only catalog check confirms:

- `profiles.is_admin` has a database default of `false`.
- The `profiles` table is owned by `postgres`; the live role grants include table-level INSERT/UPDATE for `service_role` (and table-level DML grants for `authenticated`, still constrained by RLS). The service-role profile update path is therefore a privileged route that must be traced to its actual callers and operator controls before the admin flag can be treated as fully governed.
- No authenticated column-specific grant for `is_admin` was present in the catalog output; this is not a substitute for evaluating the effective table-level privileges and RLS policies.
- The inspected role memberships show the PostgREST `authenticator` role can assume `authenticated`, `anon`, and `service_role` as designed. This does not establish that end users can assume `service_role`; the API credential boundary and all server-side secret consumers still need to be verified.

The identity lifecycle remains unverified. Continue to fail closed and do not ship an operator UI or privileged endpoint until the service-role credential custody, callers, and grant/revoke audit process are documented.


## Phase 0 service-role consumer inventory — 2026-12-10

Read-only inspection of the active Supabase Edge Function inventory and deployed function source identified these privileged consumers:

- `paypal-webhook` is active with `verify_jwt=false` and initializes a Supabase client with `SUPABASE_SERVICE_ROLE_KEY`. Its handler extracts a bearer token and calls `auth.getUser(jwt)` before continuing with the authenticated-user path. Its webhook/payment-provider handling is a separate integration boundary; it is not an Andy monitoring surface.
- `rapid-responder` is active with `verify_jwt=false` and initializes a service-role client. Its inbound WhatsApp webhook validates Meta's request signature with the configured app secret before processing messages. This is a provider-authenticated webhook, not a user-facing operator endpoint.
- `hyper-action` is active with `verify_jwt=true` and also initializes a service-role client. Its deployed source is a WhatsApp support assistant implementation. The JWT gateway setting is useful defense-in-depth, but does not by itself establish the exact caller authorization or the full scope of service-role operations.
- `smart-endpoint` is active with `verify_jwt=false`; its deployed handler reads the Authorization header, creates a client using the anon key plus that header, and calls `auth.getUser()`. This supports the previously documented explicit user-authentication check; it is not evidence of platform-admin provisioning.

The repository's tracked Edge Function source does not include every active deployed function (the deployed `rapid-responder` and `hyper-action` source was retrieved directly from the active project). This inventory identifies service-role consumers but does not establish who can read or rotate project secrets, who can deploy functions, which external systems hold service-role credentials, or how `profiles.is_admin` grants/revocations are approved and audited. Those remain unresolved custody and governance questions.

**Safety decision:** do not reuse any of these business/webhook functions for Andy's monitoring API, do not alter their JWT settings, and do not add service-role credentials to the browser or desktop app. Before a privileged Andy endpoint is designed, map the complete service-role credential custody and deployment permissions, then establish a separately audited platform-operator grant/revoke path. This was a read-only inspection; no Edge Function, secret, database object, or production setting was changed.


### Service-role operation boundaries — source-level review

A deeper read-only review of the deployed function bodies narrows the service-role access paths:

- `paypal-webhook`: its app-triggered `sync` path validates the bearer token with Supabase Auth, resolves the caller's profile, then reads the company identified by that profile. It checks PayPal's subscription `custom_id` against that company before writing subscription status/plan. Its provider webhook path verifies the PayPal transmission signature, fetches the subscription from PayPal, maps the verified subscription `custom_id` to a company, and updates subscription fields. These are billing mutations and remain completely outside Andy's remediation scope.
- `rapid-responder`: the deployed handler verifies Meta's HMAC signature on POST payloads before inserting inbound WhatsApp messages, reading the bounded conversation history, and inserting assistant replies. It uses service-role access to `wa_messages`; its `verify_jwt=false` setting is consistent with a provider webhook that performs its own signature verification. Treat message contents as customer data and never copy them into monitoring evidence or logs.
- `hyper-action`: the deployed version uses the service-role client and contains the same Meta HMAC verification / WhatsApp message-processing flow. It is configured with `verify_jwt=true` as well. The extra gateway JWT requirement does not replace provider-signature verification; preserve both until the actual Meta caller configuration and production traffic are independently confirmed. Do not repurpose this endpoint.
- `smart-endpoint`: the deployed handler validates the caller through Supabase Auth using the request Authorization header and an anon-key client. Its authenticated AI/workspace path is distinct from the service-role webhook integrations.

This source review confirms that service-role keys are used for distinct, bounded business integrations, but it is not a complete proof of least privilege: the key itself bypasses ordinary RLS, so each function's query/update predicates and its webhook/authentication boundary are part of the security perimeter. It also does not reveal project secret access grants, key rotation history, GitHub environment protection, or the full human approval/audit process for changing `profiles.is_admin`.

**Andy boundary:** no use of the billing sync/webhook, WhatsApp message store, or broad admin/support RPCs for monitoring. Andy's future ingestion should write only the dedicated monitor/incident tables; operator reads should return only minimal health/incident metadata. Continue to fail closed until the missing credential-custody and admin grant/revoke evidence is obtained.


## Scheduler and execution readiness audit — 2026-12-10

Read-only inspection of the active production database catalog found:

- Installed extensions include `pgcrypto` and `uuid-ossp`.
- `pg_cron` and `pg_net` are not installed.
- No `cron` or `net` scheduler relations or `cron.schedule/unschedule/alter_job` routines were found.
- The repository's current `.github/workflows/cmms-quality.yml` is triggered by `pull_request` and `push`; it has no `schedule` or `workflow_dispatch` trigger and is a CI quality workflow, not an operations monitor.

**Conclusion:** there is currently no verified in-database scheduler or repository-hosted scheduled monitor for Andy. Do not describe the monitor as running, 24/7, or alerting. The monitoring schema is only a storage foundation until an execution service, scheduler, heartbeat/freshness policy, alert delivery, retry/idempotency rules, and operator runbook are implemented and independently verified.

**Design decision (not yet implemented):** keep monitor execution outside customer-facing request handlers. Prefer a dedicated, narrowly scoped scheduled worker with a dedicated credential that can write only the monitoring tables. Do not distribute the Supabase service-role key to a GitHub Actions job, browser, or desktop client. If a platform scheduler is selected later, first verify its availability, secret handling, failure/retry semantics, observability, and kill-switch behavior in a non-production environment. A missing scheduler extension is not permission to install one in production.

No production extension, scheduler, workflow, secret, or database object was changed during this audit.


## Dedicated worker trust boundary — design gate (2026-12-10)

The worker must be treated as a separate security principal, not as a background mode of the customer-facing app.

### Required boundary

- The scheduler may trigger work, but it must not itself become the authority for database access. The worker authenticates independently and validates each run's scope and policy.
- The worker must not receive the Supabase `service_role` key unless a documented security review proves there is no narrower supported credential boundary and records the residual blast radius. The current service-role key bypasses ordinary RLS and is used by unrelated billing and messaging integrations.
- Preferred target: a dedicated worker identity whose database permissions are limited to the three Andy monitoring tables and only the operations required for observation/incident upsert/event append. It must have no access to profiles, customer business tables, billing, WhatsApp messages, secrets, or arbitrary SQL execution.
- If the hosted Supabase environment cannot securely provision and rotate such a principal, stop and evaluate a separately isolated worker service/database boundary. Do not silently fall back to the broad service-role key.
- The worker accepts only registered check identifiers and bounded typed parameters. No caller-supplied SQL, table names, arbitrary URLs, shell commands, or free-form remediation instructions.
- Every execution records a stable run ID, check key/version, start/end time, result, freshness, bounded retry count, and sanitized evidence reference. Duplicate delivery must be idempotent.
- Scheduler credentials and worker credentials are distinct. The scheduler can enqueue/trigger; it cannot read tenant data or perform business mutations.
- A kill switch must stop writes and retries immediately while preserving read-only status access and alerting on worker/scheduler failure.

### Minimal permission matrix

| Principal | Permitted | Explicitly denied |
| --- | --- | --- |
| Scheduler | Trigger a registered worker run; observe run outcome | Customer data, incident lifecycle edits, business mutations |
| Andy worker | Read approved health signals; write monitor observations; deduplicate/upsert incidents; append events | Profiles/admin grants, tenant business records, billing, WhatsApp content, secrets, arbitrary SQL |
| Tenant user | Read incidents permitted by existing company/site policy | Platform incidents, other tenants, monitor-write operations |
| Platform operator | Read platform health and authorized incident metadata through a separately authenticated path | Implicit customer-data access or unrestricted service-role operations |

This matrix is a target, not a claim about current deployed permissions. The present migration grants its service-side writer role broader table-level access than the eventual dedicated-worker target; no worker credential or scheduler has been provisioned.

### Fail-closed acceptance tests before worker implementation

1. A worker credential can write only the Andy monitoring surface; direct reads/writes against profiles, companies, sites, invoices, quotes, billing, and WhatsApp tables are denied.
2. A scheduler credential cannot connect as the worker or invoke database writes.
3. Missing, expired, malformed, replayed, or revoked worker credentials fail closed.
4. Unknown check keys, oversized payloads, invalid scope combinations, stale timestamps, and untrusted evidence references are rejected.
5. Concurrent duplicate deliveries converge on one incident fingerprint and append only valid lifecycle events.
6. Worker timeout, partial failure, retry exhaustion, scheduler outage, and kill-switch activation are observable and do not mark stale checks healthy.
7. Tenant isolation and platform-only confidentiality remain intact across worker writes and authenticated reads.

**Current decision:** continue design and disposable-environment tests only. Do not provision credentials, install a scheduler extension, add secrets to CI, create production roles/functions, or apply the migration until the credential model is proven in a non-production environment and separately approved.


### Current migration privilege caveat

The current foundation migration grants the existing Supabase `service_role` table-level `SELECT/INSERT/UPDATE` on `andy_incidents`, `SELECT/INSERT` on `andy_monitor_checks` and `SELECT/INSERT` on `andy_incident_events`. It explicitly revokes event UPDATE/DELETE/TRUNCATE. This is acceptable only as a server-side foundation boundary for the current test model; it is **not** the final dedicated-worker permission design. In particular, table-level incident UPDATE would allow that broad role to change lifecycle and acknowledgement fields, so the existing `service_role` must not be handed to a new worker or scheduler.

Before a real worker is implemented, replace broad table-level writer access with a reviewed narrow interface: ideally dedicated database role grants limited to approved columns/operations, or narrowly scoped database functions with fixed SQL and validated arguments. Test both allowed operations and explicit denial of every other table/column/action. Do not rely on RLS alone for a role with `BYPASSRLS`.


## Andy operational authority and customer-data privacy boundary — 2026-12-10

The product requirement is **broad operational authority without unrestricted personal-data authority**. Andy is responsible for configuring and maintaining the STEADYFIX system for each subscribing client, but must not become a general-purpose administrator of that client's private information.

### Permitted operational scope (subject to tenant scope and policy)

- Configure company-specific application and desktop experience, enabled modules, industry layouts, workflows, operational settings, and approved integrations without changing the shared core product or another company's environment.
- Set up operational schedules, maintenance plans, work queues, departments, asset/service workflows, and operational role assignments.
- Monitor application, database, integration, device/desktop, security-posture, and service-health signals; run approved diagnostics and bounded, reversible system-level repairs.
- Inspect subscription and invoice metadata required for billing operations: account/company reference, plan, amount due, currency, due date, provider-verified payment state, transaction/reference identifier, and subscription entitlement.
- Reconcile payment status against authoritative provider responses and the company's subscription terms. Apply the configured grace period, reminders, escalation, and access restriction/suspension policy when a payment is confirmed overdue or a subscription is otherwise legitimately inactive.
- Restore the appropriate service entitlement after authoritative confirmation of payment or an authorized billing resolution.

### Explicitly excluded customer information and high-impact actions

Andy must not receive general access to personal profiles, identity documents, private contact details, personal messages, support conversation contents, passwords, authentication secrets, session tokens, payment-card/bank credentials, or the contents of customer business records merely because those records exist in the tenant. Monitoring evidence must use minimized metadata and sanitized references, not raw personal or message content.

Andy must not change, export, disclose, or delete personal information; impersonate a user; reset credentials; grant itself or another actor elevated identity privileges; change trusted platform-admin status; or bypass tenant/site access controls. Where a workflow genuinely requires personal information, the user or an explicitly authorized human administrator handles that step through the existing protected interface. Operational role assignment is limited to predefined company roles and cannot confer platform-operator authority.

### Payment enforcement safeguards

- Payment state must come from a verified payment-provider event/API response or an independently reconciled trusted billing record—not a client-side flag, an unverified webhook payload, or an AI inference.
- Apply the exact plan terms and configured grace period; account for pending, delayed, disputed, refunded, reversed, and duplicate events before changing entitlement.
- Before restriction, record the authoritative reason, relevant billing reference, policy/version, timestamps, and notification/escalation outcome. Give the customer the configured notice and a clear billing-resolution route.
- Restrict only the contracted service entitlement. Do not delete customer data, erase history, or block access to essential billing/support/appeal information as a payment response.
- Restore access idempotently after verified settlement or an authorized exception. Ambiguous or conflicting billing states must be escalated for human review rather than triggering automatic suspension.
- Refunds, chargebacks, payment-method changes, financial adjustments, and contract exceptions remain human-approved actions.

### Authorization implementation rule

Represent Andy's authority as separate server-side capabilities, not one all-powerful admin flag: for example, `tenant.configuration.manage`, `operations.schedule.manage`, `operations.health.read`, `security.posture.read`, `billing.subscription.read`, and `billing.entitlement.enforce`. Each capability must be checked against the authenticated company/site and a versioned policy on the server. Sensitive identity, personal-data, financial-instrument, platform-security, and production-release capabilities are absent from Andy's grant set and require a separate authorized human path.

This is the target product authorization contract, not a claim that these capabilities are currently implemented or deployed. The current monitoring foundation does not grant Andy any new production permissions. Implement each capability separately with positive and negative tests, audit history, staging acceptance, and explicit release approval.


## Phase 0B — dedicated worker credential and permission proof plan (2026-12-10)

**Status: design and acceptance plan only. No role, credential, scheduler, secret, or production object has been created.**

The current service-role key is not an acceptable default worker credential. It bypasses ordinary RLS and is already consumed by billing and messaging integrations. The worker boundary must be proven with a disposable/non-production Supabase project before implementation work can introduce a credential or write path.

### Gate A — establish the trusted control plane

Before creating a worker identity, record and independently verify:

1. Which named human principals can access the Supabase project, database owner credentials, Edge Function deployment, project secrets, and GitHub environments.
2. Which systems and people can read, rotate, or replace the service-role key; where copies exist; and how rotation is audited.
3. The authoritative approval path for granting and revoking platform-operator status, including who approves, who executes, evidence retained, and how emergency revocation is tested.
4. Whether any out-of-band automation or support process can update `profiles.is_admin`, and whether those actions produce an independently reviewable audit record.
5. A tested incident procedure for a compromised worker credential, including revocation, rotation, scheduler pause, and verification that the old credential no longer works.

Evidence must identify the control owner and verification date. A repository search or database catalog scan alone is not proof of secret custody or human approval controls. If any item remains unknown, platform-operator endpoints and privileged worker provisioning remain blocked.

### Gate B — prove the narrowest viable database identity

In a disposable Supabase project, compare two designs without connecting either to production:

- **Dedicated database role:** a non-login owner-managed role and a separate login/credential for the worker; no `BYPASSRLS`, no superuser, no membership in `service_role` or other privileged roles, no inherited business-table grants, and no ability to create roles, schemas, extensions, functions, or arbitrary objects. Grant only the exact monitoring operations that have been reviewed.
- **Fixed database interface:** if direct grants cannot express the required boundary safely, expose a small set of fixed-purpose database functions with validated typed arguments. Pin a safe `search_path`, schema-qualify referenced objects, revoke default/public execution, grant execution only to the dedicated worker identity, and ensure the function cannot accept SQL, object names, arbitrary URLs, or dynamic commands. Review SECURITY DEFINER ownership and every reachable operation.

Do not assume that a custom role is narrow merely because it has a different name. Verify effective privileges, role memberships, inherited grants, default privileges, function execution rights, RLS bypass attributes, and access through views/triggers/functions from a real session authenticated as the worker.

The scheduler identity must be separate from the worker identity. It may trigger a registered job but must not connect as the worker, read monitoring evidence, or write database rows. A scheduler secret must not be sufficient to invoke arbitrary worker operations.

### Database function security constraint

A fixed-purpose database function is not automatically a safe boundary. The default design should use `SECURITY INVOKER` and ordinary grants. Do not add `SECURITY DEFINER` merely to make a worker write succeed: it executes with the function owner's privileges and can bypass the caller's RLS boundary. If a non-invoker function is proven unavoidable in an isolated prototype, it requires a separate security review of ownership, a non-exposed schema, pinned safe `search_path`, fully qualified object references, explicit revocation of default `PUBLIC` execution, minimal function-owner grants, argument validation, and negative tests using the actual worker credential. No function should accept SQL, relation names, arbitrary URLs, or dynamic commands. This is a design constraint only; no function or role has been created.

### Gate C — minimum worker operation contract

The first worker release is observation-only. Its input contract is a versioned, registered check key plus bounded typed parameters and an authenticated run identifier. Its outputs are limited to:
- append a check observation with an explicit result and freshness;
- create or deduplicate an incident using a server-derived stable fingerprint;
- append an incident event without rewriting prior history.

The worker must not acknowledge, resolve, delete, or arbitrarily edit incident lifecycle state in the first release. Human operator workflows own acknowledgement and resolution. The existing foundation's broad `service_role` incident UPDATE grant is not to be copied into a worker role; before worker implementation, replace that broad grant model with the reviewed narrow interface and test it against the real effective role.

No customer business data, profiles, billing records, WhatsApp content, credentials, secrets, or arbitrary SQL are in the worker's reachable data surface. External health checks use a fixed allowlist of service targets maintained by trusted configuration, not a URL supplied in a job payload. Evidence is sanitized and bounded.

### Gate D — executable negative-test matrix

Run these tests in the disposable project using actual worker and scheduler credentials, not a superuser or simulated RLS role:

| Test | Expected result |
| --- | --- |
| Worker writes a valid registered check observation | Allow |
| Worker creates/deduplicates a valid scoped incident | Allow |
| Worker appends a valid incident event | Allow |
| Worker updates/deletes/truncates incident event history | Deny |
| Worker acknowledges/resolves/deletes an incident in phase 1 | Deny |
| Worker reads or changes profiles / `is_admin` | Deny |
| Worker reads companies, sites, invoices, quotes, stock, work orders, billing, or WhatsApp content | Deny |
| Worker executes privileged support/admin/billing routines | Deny |
| Worker creates roles, objects, functions, extensions, or runs arbitrary SQL | Deny |
| Scheduler connects as worker or writes monitoring tables | Deny |
| Revoked/expired/rotated worker credential is reused | Deny |
| Unknown check key, unbounded payload, invalid tenant/site pairing, replayed run ID, or caller-selected URL | Deny |
| Duplicate concurrent delivery for the same fingerprint | One incident; append-only valid events |
| Kill switch enabled during retry or partial failure | Stop new writes/retries; never report stale checks healthy |

Also test timeouts, retry exhaustion, database unavailability, partial writes, concurrent deduplication, credential rotation while jobs are queued, and recovery after scheduler restart. Capture the effective grants and role attributes alongside test output.

### Gate E — implementation and release sequence

1. Obtain and record Gate A evidence from the project/security owners.
2. Create an isolated non-production project or disposable database with no production secrets or customer data.
3. Prototype the dedicated role and fixed interface; choose the narrower design only after effective-privilege testing.
4. Add automated setup and teardown plus positive and negative PostgreSQL/Supabase integration tests.
5. Prove credential issuance, secure storage, rotation, revocation, scheduler/worker separation, and kill-switch behavior.
6. Review the design and test evidence before implementing monitor execution or alert delivery.
7. Complete staging, web/mobile, Electron, tenant-isolation, incident-routing, and failure-mode acceptance.
8. Obtain separate explicit release approval before any production migration, credential, scheduler, or deployment change.

**Stop conditions:** any need for the broad service-role key; any unexplained inherited privilege; any path to personal/customer records; any unverified admin grant/revoke process; any scheduler able to impersonate the worker; or any test that only passes when run as a privileged database owner. On a stop condition, do not work around it by broadening grants. Return to the security design and document the blocker.



## CI trust-boundary review — current quality workflow (2026-12-10)

Read-only review of `.github/workflows/cmms-quality.yml` on the feature branch:
The feature-branch `.github/workflows/` directory inventory returned exactly one tracked workflow file: `cmms-quality.yml`. This narrows the repository-file review to that workflow at this commit; it does not cover organization-level automation, external GitHub Apps, repository/environment secret access, or automation outside the checked-in workflow directory.


- The workflow is triggered by pull requests and pushes affecting the listed CMMS, migration, function, test, package, and workflow paths. It is a test workflow, not a recurring production monitor.
- Workflow-level GitHub token permissions are explicitly `contents: read`.
- The job provisions a disposable PostgreSQL 16 service with test-only credentials and runs repository regression/browser checks.
- The workflow currently contains no deployment, production migration, scheduler installation, or production-monitor execution step.
- No Supabase production key or other privileged runtime credential is referenced in the workflow file reviewed.

**Limits of this review:** inspecting this workflow file does not reveal repository/environment secret values, secret access grants, organization-level policy, external CI integrations, or all workflows/actions configured elsewhere in GitHub. It is not proof that no such secrets or privileged automation exist. Before worker implementation, enumerate repository and organization Actions workflows, environments, deployment protections, reusable workflows, third-party app access, and secret administrators using an authorized administrative review. Do not expose secret values during that review.

**Decision:** keep CI as disposable regression infrastructure only. Do not add production credentials or scheduled monitoring to this workflow. A future worker/scheduler must use the separately reviewed identity boundary and non-production proof gates above.


### Disposable worker-role regression result and deduplication boundary — 2026-12-10

The PostgreSQL CI fixture now creates simulated `andy_monitor_worker` and `andy_monitor_scheduler` roles. The worker role is non-login, non-superuser, non-inheriting, has no `BYPASSRLS`, and receives INSERT-only grants for the three monitoring tables plus registered-key/event-type INSERT policies. The fixture verifies that it can append synthetic observations, incidents, and events while being denied incident reads/lifecycle updates, event deletion, profile/invoice/WhatsApp/support-ticket reads, and service-role membership. The scheduler role is denied monitoring writes and worker membership.

The fixture also verifies tenant/platform visibility, tenant/site integrity, tenant write denial, append-only event history, and duplicate-fingerprint uniqueness. The latest GitHub Actions run for commit `9c2baff7a026b6b7e5bde2aa5aa0d4353b118b27` completed successfully: all 18 substantive quality/browser regression steps passed, including Andy monitoring, quote conversion, stock concurrency, Logistics, Fleet, and responsive PDF/native-share browser tests.

**Important limits:** these are disposable PostgreSQL role simulations using `SET ROLE`, not a real hosted Supabase login, credential, or scheduler integration test. They do not prove secret custody, credential issuance/rotation/revocation, or the hosted platform's effective grants. No production role, credential, scheduler, extension, or migration has been created or changed.

**Deduplication is not yet an implemented worker operation.** The current unique index prevents duplicate incident rows, but an INSERT-only worker receives a uniqueness conflict on a repeated fingerprint; it cannot safely increment `occurrence_count`, refresh `last_seen_at`, or retrieve the existing incident ID. Do not describe this as complete incident upsert/deduplication. Before worker execution, prototype and test a narrowly scoped operation that updates only the repeat-observation fields while preventing changes to fingerprint, scope, severity, status, acknowledgement/resolution fields, or event history. Compare column-level UPDATE grants plus restrictive RLS with a fixed-purpose `SECURITY INVOKER` interface; verify effective privileges and concurrent duplicate delivery using the actual dedicated worker credential in an isolated Supabase project. Do not solve this by granting broad incident UPDATE or by handing the worker `service_role`.


### Column-scoped repeat-upsert prototype — CI verified (2026-12-10)

A disposable PostgreSQL prototype now tests a narrower repeat-observation operation for the worker role:

- The worker receives column-level SELECT only for incident identity/scope/fingerprint/check-key and repeat metadata (id, scope_type, company_id, site_id, fingerprint, check_key, last_seen_at, occurrence_count).
- The worker receives column-level UPDATE only for last_seen_at and occurrence_count; it does not receive table-level UPDATE.
- A worker-only SELECT/UPDATE RLS policy is limited to the registered check keys in the fixture.
- A repeated fingerprint is submitted with INSERT ... ON CONFLICT DO UPDATE, incrementing the occurrence count and refreshing the last-seen timestamp.
- The fixture asserts that the repeat increments the count exactly once and that the original incident title remains unchanged. Existing negative checks continue to reject lifecycle changes, event-history deletion, and access to profile, invoice, WhatsApp, and support-ticket fixture tables.

GitHub Actions run #1967 (run ID 48573039802) passed on commit 809eb419f1e2f0b962cc26d2044f3abfe66d0d9a; all 18 substantive quality/browser checks completed successfully, including the Andy monitoring regression and responsive PDF/native-share browser tests.

**What this proves:** PostgreSQL's column-level grants and RLS can support this narrowly scoped, sequential repeat-upsert pattern in the disposable CI fixture without granting broad incident UPDATE.

**What it does not prove:** this is not a concurrent duplicate-delivery test, not a real hosted Supabase login/credential test, and not proof of the hosted project's effective grants or worker secret custody. It also does not implement or deploy a monitoring worker. The next gate is a concurrency test and a real isolated Supabase permission proof using the dedicated worker identity. If either requires broad table access, service-role credentials, or access to customer data, stop and redesign.

No production migration, role, credential, scheduler, extension, or deployment was created or changed.


### Concurrent repeat-upsert regression — CI verified (2026-12-10)

The disposable PostgreSQL test now launches two independent `psql` sessions concurrently with the same registered platform incident fingerprint. Both execute the same column-scoped `INSERT ... ON CONFLICT DO UPDATE` operation. The test waits for both sessions and asserts the final `occurrence_count` is exactly 2. This exercises PostgreSQL's unique-conflict serialization for this fixture and catches a lost increment or duplicate-row outcome.

GitHub Actions run #1974 (run ID 48575158845) passed on commit `fa838541f72d966a5094a15b29585b17497837c7`; all 18 substantive quality/browser steps passed, including the Andy monitoring and tenant-isolation regression.

**Boundary:** this is a two-session concurrency regression against disposable PostgreSQL, not a hosted Supabase worker-authentication test, not a high-volume/load test, and not evidence that production grants or credentials are ready. The worker remains a simulated `SET ROLE` principal. The next gate is a separately provisioned isolated Supabase project and real dedicated worker identity, with effective grants and credential lifecycle verified. No production resource was changed.

### Hosted sandbox worker-grant qualification — 2026-12-10

A disposable Supabase project, **STEADYFIX Andy Operations Sandbox** (`tkutnxashjtotzvygpjf`), is active in `eu-central-1` and contains synthetic fixtures only. No production customer data or production secrets were copied.

The latest sandbox migration, `tighten_andy_worker_column_insert_grants`, removes broad table-level INSERT from the simulated worker and grants INSERT only on the reviewed columns:
- `andy_monitor_checks(check_key, scope_type, status, summary)`
- `andy_incidents(scope_type, fingerprint, check_key, severity, title)`
- `andy_incident_events(incident_id, event_type, summary)`

Effective catalog/privilege checks confirmed that the worker remains NOLOGIN, non-superuser, non-createdb, non-createrole, non-inheriting, non-replication, and without BYPASSRLS or membership in `service_role`. It has no table-level INSERT on the monitoring tables; it cannot insert incident `resolved_at` or `status`, cannot update incident title, and cannot insert event metadata. Repeat-observation updates remain limited to the approved repeat metadata columns.

The same code commit, `2b1dce2a9829282cbc8dc1c66f17672f87a2673a`, passed GitHub Actions run #1990 (run ID `48594803760`). The run completed all 18 substantive quality/browser checks, including Andy monitoring/tenant isolation, quote conversion, stock concurrency, Logistics, Fleet, device-ingestion privileges, PDF download/native-share browser tests, and purchase/work-order integrity guards.

**Qualification:** this is stronger hosted-database grant evidence than the disposable PostgreSQL `SET ROLE` fixture, but it is still a non-login role simulation, not proof of an authenticated worker session or real credential lifecycle. No Edge Function, scheduler, worker login, secret, or production object was created. Scheduler/worker separation, secure credential issuance/rotation/revocation, kill-switch execution, alert routing, and restart/recovery tests remain open gates. Production remains untouched and PR #128 remains draft/unmerged.


### Hosted sandbox execution-boundary recheck — 2026-12-10

A follow-up catalog check of the disposable Supabase sandbox confirmed the distinction between the CI role fixture and the hosted project:

- The hosted project contains `andy_monitor_worker` as a NOLOGIN role with no elevated role attributes and no membership in `service_role`.
- No `andy_monitor_scheduler` role exists in the hosted project. The scheduler role currently exists only in the disposable PostgreSQL CI fixture.
- `pg_cron` and `pg_net` are available in the extension catalog but are not installed. Consequently, there is no hosted `cron.job` relation or configured cron job.
- No Edge Function, authenticated worker login, credential, secret, or scheduler has been provisioned.

This confirms that the hosted sandbox has qualified the worker's database grants only; it has not qualified an executable worker identity or scheduler separation. Installing extensions or creating a scheduler before the worker credential boundary is proven would reverse the required security order, so execution remains blocked.

The docs-only follow-up commit `89ed0ada4ed7c43fdd76603c729ab8d3149d53a4` was covered by GitHub Actions run #1992 (run ID `48597048320`). The workflow completed successfully, including all 18 substantive quality/browser steps. This validates the repository state and regression suite; it does not change the hosted execution limitation.

**Next implementation gate:** prove an authenticated, least-privilege worker session and its credential issuance, rotation, and revocation in the isolated project. Only after that should a distinct scheduler principal and kill-switch/recovery path be implemented and tested. No production resources were changed.


### Supabase Edge Function credential capability review — 2026-12-10

Current Supabase documentation was checked before selecting an execution design. The hosted Edge Function runtime exposes project-level publishable keys and secret API keys by default; the secret key bypasses RLS. Legacy `SUPABASE_SERVICE_ROLE_KEY` is likewise documented as bypassing RLS and must never be exposed to browser or desktop clients.

This confirms an important implementation constraint: simply moving the worker into an Edge Function does **not** create a least-privilege database identity. Using the default secret/service-role key would give the worker a broad project credential, contrary to the worker contract. A user JWT/publishable-key client preserves RLS, but does not itself grant the dedicated monitoring-writer capability.

Therefore the current tool-supported deployment path cannot yet prove the desired worker boundary: the available function deployment action does not provide a separate secret-management/rotation action, and no dedicated authenticated worker credential has been provisioned. Do not deploy a placeholder function, pass a secret in source, or silently use the built-in broad secret key.

**Architecture gate:** evaluate a separately managed worker runtime/credential store that can hold a narrowly scoped database credential, or design an explicitly authenticated fixed-purpose interface that does not rely on broad service-role access. Any chosen approach must prove credential custody, rotation, revocation, replay protection, scheduler separation, and actual effective database privileges in the isolated project before it is eligible for production review.

Reference checked: Supabase Edge Function environment-variable documentation (`https://supabase.com/docs/guides/functions/secrets`). Documentation review only; no secrets were read or changed, and no function was deployed.


### Supabase named-secret key model recheck — 2026-12-10

A second review of the current Supabase API-key migration guidance clarifies an important distinction:

- New named secret API keys can be created and revoked independently, which improves per-service rotation and limits the blast radius of a leaked key compared with sharing one default key.
- **Every secret API key still bypasses Row Level Security and has full project data access.** Naming a key for Andy does not make its database permissions narrow.
- The recommended `@supabase/server` `auth: 'secret'` mode provides a secret-key-authenticated admin client; it is therefore not an acceptable substitute for a dedicated least-privilege worker database identity.
- A user-authenticated Edge Function can preserve RLS, but it still needs a narrowly scoped authorization model for platform monitoring writes. Do not grant ordinary tenant users this capability or trust caller-supplied tenant/scope fields.

Accordingly, a named secret key may improve rotation hygiene only if it is used by a separately reviewed backend component whose broad privileges are explicitly accepted. It does not satisfy Andy's restricted-worker contract. The execution gate remains: prove a credential that can write only the reviewed monitoring operations, cannot read customer/business content, cannot change incident lifecycle or immutable event history, and can be independently rotated and revoked. Validate the effective database privileges using the actual authenticated runtime identity in the isolated project before considering any scheduler or production rollout.

References checked:
- Supabase API-key migration guide: `https://supabase.com/docs/guides/getting-started/migrating-to-new-api-keys`
- Supabase Edge Function authorization headers: `https://supabase.com/docs/guides/functions/auth-headers`
- Supabase Auth integration for Edge Functions: `https://supabase.com/docs/guides/functions/auth-legacy-jwt`

Documentation and architecture review only. No API keys or secrets were created, read, rotated, or changed; no Edge Function or scheduler was deployed; production remains untouched.


### Sandbox baseline security finding — companies/sites RLS — 2026-12-10

The Supabase security advisor for the disposable Andy sandbox reports two critical findings: RLS is disabled on `public.companies` and `public.sites`.

A read-only catalog inspection confirmed:
- `relrowsecurity = false` and `relforcerowsecurity = false` for both tables.
- Neither table has any PostgreSQL RLS policies.
- Table ACLs include `anon` and `authenticated` alongside the owner/service roles.

These are shared core tenancy tables and the finding is outside the scope of the Andy monitoring migration. Do not enable RLS or revoke grants as an incidental Andy change: that could break existing signup, company/site resolution, invitations, desktop/app flows, or backend functions. Before any sandbox or production remediation, map every consumer, inspect existing access patterns and intended company/site visibility, design explicit least-privilege policies, and run full signup/invite, tenant-isolation, app/desktop and operational regression suites. Confirm the production project's own state independently; sandbox findings must not be assumed to describe production.

This is a verified sandbox baseline exposure and a blocking security issue for any claim that the sandbox is generally security-clean. It does not establish that data was accessed or that production is affected. No grants, policies, tables, or production resources were changed during this inspection.

The same sandbox check confirmed `andy_monitor_worker` remains NOLOGIN and without elevated attributes or `service_role` membership; no `andy_monitor_scheduler` role or Edge Functions are present. CI run #1995 (run ID 48605365202) passed all 18 substantive syntax, regression, browser PDF/native-share, purchase-order and work-order checks for the preceding documentation commit. This CI result does not remediate the RLS findings.


### Companies/sites consumer trace — 2026-12-10

A source-level consumer trace was started against the PR branch, with read-only inspection of the disposable sandbox:

- The login/signup flow calls the `signup_company` RPC to create a company and first site, and `accept_invite` to join an existing company. It then reads the profile with an embedded `companies(name)` relationship.
- The company home page selects rows from `public.sites` without an explicit `company_id` filter, lists the results, and allows managers to create a site through `add_site`. It also creates invitation rows with a company ID and selected site IDs.
- The main app likewise selects `public.sites` without an explicit company filter to populate its site selector. It reads the current company by `companies.id = me.company_id` and separately loads company-scoped settings/subscription metadata.
- Therefore, the unfiltered site reads appear to rely on database policy enforcement for tenant isolation. A policy must derive the authorized company from the authenticated identity and constrain site visibility; it must not trust a caller-supplied company ID. Company reads also need an explicit authenticated-company boundary while preserving the signup/invitation RPC contract.

The hosted sandbox is not yet a faithful environment for validating these flows: a read-only function catalog query found only `auth_company()` and `auth_site_ok(uuid)` among public functions matching company/site/signup/invitation names. The application-required `signup_company`, `accept_invite`, and `add_site` RPCs were not present in that sandbox query result. This is a sandbox fixture/schema coverage gap, not evidence that those RPCs are absent from production or the repository's full migration history.

**Remediation remains blocked pending complete source/migration and production-independent schema mapping.** The next safe steps are to trace the RPC definitions and all policies/triggers/foreign keys in the full migration history, restore a representative disposable test schema containing the signup/invitation/site RPCs, and then test cross-company site reads, company reads, signup, invite acceptance, site creation, and desktop/app boot under the proposed policies. No RLS, grants, RPCs, or production objects were changed.

### Production companies/sites ACL and default-privilege audit — 2026-12-10

A read-only comparison against the live production project (wqggnimaglsikdusbvuh) establishes that its companies/sites baseline is materially different from the disposable sandbox:

- Production has RLS enabled on both public.companies and public.sites.
- The production companies table has an authenticated SELECT policy constrained by id = auth_company().
- The production sites table has an authenticated SELECT policy constrained by company_id = auth_company() and auth_site_ok(id), plus a manager/owner update policy.
- The anon role has no effective table privileges on either production table.
- This does not validate every policy or prove all tenant paths safe; it is a focused read-only check of these two core tables.

**Critical separate ACL finding:** PostgreSQL reports that the authenticated role has effective TRUNCATE and TRIGGER privileges on both production tables (as well as broad table-level privileges). Row-level security does not constrain TRUNCATE. No destructive statement was run. This means the current RLS policies alone are not a sufficient protection against a compromised or malicious authenticated database session.

The production default-privilege catalog also contains broad defaults for new public tables, including anon and authenticated receiving arwdDxtm privileges from both supabase_admin and postgres grantors. The existing anonymous-access migration revokes privileges on tables that already exist at migration time; it does not, by itself, neutralize broad default ACLs for future tables. This is a potential recurring exposure and requires a controlled default-privilege remediation plan plus an audit of existing objects.

Migration history is not synchronized between environments: production currently records 30 migration versions, latest 20261130172031; the disposable sandbox records 8 versions, latest 20261210163631. Therefore sandbox findings cannot be projected onto production, and the sandbox is not a faithful production schema fixture.

**No production or sandbox grants, default privileges, RLS policies, tables, or functions were changed.** No TRUNCATE/DDL privilege was exercised. Before remediation, enumerate all public tables and effective ACLs, identify grantors/owners and all application consumers, then prepare a narrowly scoped migration that removes nonessential TRUNCATE/TRIGGER and unsafe default grants without breaking authenticated CRUD paths. Validate against a production-like disposable schema, including signup, invitations, company/site reads, desktop/app flows, tenant isolation, and migrations that create future tables. Production remediation requires explicit release approval.

### Full production public-table ACL sweep — 2026-12-10

A read-only catalog sweep covered all 58 ordinary/partitioned tables in the live production public schema:

- All 58 currently have RLS enabled; this is positive but does not replace privilege review.
- 47 of 58 grant authenticated the TRUNCATE privilege and 47 grant authenticated the TRIGGER privilege. RLS does not constrain TRUNCATE, and TRIGGER is not a routine tenant CRUD capability. This is a broad privilege issue, not isolated to companies/sites.
- Four tables retain effective anon table grants: company_industry_profile_revisions, company_industry_profiles, industry_catalog, and work_order_time_entries. Their currently inspected policies target the authenticated role, not anon. Because RLS is enabled, the grants alone do not prove anonymous rows are readable or writable; nevertheless, these grants violate the intended anonymous-deny baseline and must be explicitly reconciled.
- The industry catalog has an authenticated read policy for active rows; the two company industry profile tables have company-scoped policies; work_order_time_entries policies are company/site/role scoped. The policy role is authenticated, not anon.
- No table data was read for this ACL sweep, and no privilege was exercised.

The previous default-privilege catalog review remains relevant: broad defaults exist for future public tables under both supabase_admin and postgres grantors. The remediation must address both existing ACLs and future-object defaults. Do not blindly REVOKE ALL on all tables: several tables have deliberately narrower ACLs (for example logistics tracking, signoffs, and conversation membership) and those least-privilege contracts must be preserved.

Recommended remediation design: generate an explicit per-table ACL inventory and allowlist; remove authenticated TRUNCATE/TRIGGER across public application tables unless a documented backend-only need is proven; remove anon grants on the four named tables unless a documented public use case is proven; correct default privileges for each actual object-creating grantor; then re-grant only the required SELECT/INSERT/UPDATE/DELETE operations per table. Validate role memberships, SECURITY DEFINER RPCs, storage/device ingestion, app and desktop flows, signup/invites, realtime, billing webhooks, and all tenant-isolation regression tests in a production-like disposable environment. Production changes require explicit release approval.

**No production or sandbox objects, data, grants, defaults, policies, or migrations were changed.**

### Company onboarding and invitation access trace — 2026-12-10

Read-only source review of `maintdesk_login.html` and the checked-in migration set confirms the following application access paths:

- New-company onboarding calls `signup_company(p_company, p_site, p_name)`, then saves the selected industry profile. The login page requires a returned company UUID and deliberately avoids blindly retrying company creation after a successful RPC.
- Invitation acceptance calls `accept_invite(p_token, p_name)`.
- The company home page reads `sites(id,name)` without a browser-supplied company filter, so its isolation depends on the database RLS policy.
- Site creation calls `add_site(p_name,p_address)`; invitations are inserted with the signed-in company ID, selected site IDs, role, email, and inviter.
- Profile routing reads the signed-in user's profile with the embedded company name.

The checked-in `202611120001_subscription_entitlement_enforcement.sql` defines `accept_invite` and `add_site` as SECURITY DEFINER functions, with caller identity/role, subscription, invitation-email/token/expiry, and company/site membership checks. The same migration revokes PUBLIC/anon execute and grants authenticated execute for `signup_company(text,text,text)`, but the function body is not present in the checked-in migrations or the checked-in `steadyfix_fleet_workshop.sql` baseline reviewed here. Repository-wide code search also did not locate that definition. This is a migration/reproducibility gap to resolve before a fresh environment can be considered production-equivalent; do not invent or replace the signup function until its live definition and complete behavior are captured and reviewed.

The current production company/site RLS policies were separately verified in the live read-only audit: company reads are constrained by `auth_company()`; site reads are constrained by `auth_company()` and `auth_site_ok(id)`. This is why the unfiltered site query can remain tenant-scoped when the production policy is effective. Preserve and test those exact policies in any permission remediation.

CI verification update: GitHub Actions run #1998 (run ID `48613723019`) completed successfully for commit `eb4dd1a3de1b5aa7131f5b79f1b67b9d09c62312`. Its `syntax-and-safety` job passed all substantive checks, including the Andy PostgreSQL tenant-isolation regression, Logistics/Fleet/database safeguards, and responsive PDF/share browser tests. This validates the tested branch suite; it does not prove live production signup, invite, ACL behavior, or deployed Andy monitoring.

No production grants, policies, migrations, customer data, or live settings were changed during this review.
