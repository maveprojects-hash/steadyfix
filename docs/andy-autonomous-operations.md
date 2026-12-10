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
