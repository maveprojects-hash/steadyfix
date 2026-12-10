# Andy worker sandbox validation

Date: 2026-12-10

## Environment

A separate non-production Supabase project was created for this proof:

- Project: STEADYFIX Andy Operations Sandbox
- Project ref: `tkutnxashjtotzvygpjf`
- Region: `eu-central-1`
- Project creation estimate returned by the connected Supabase control plane: **$0/month**
- Production project: not modified

The sandbox contains synthetic fixture companies/sites only. No production customer records, production secrets, or production credentials were copied.

## Work performed

1. Created minimal synthetic `companies` and `sites` fixtures and test-only company/site context helpers.
2. Applied the Andy monitoring foundation to the sandbox: check observations, deduplicated incidents, append-only incident events, scope constraints, tenant read policies, and event-history restrictions.
3. Created a separate `andy_monitor_worker` role with:
   - `NOLOGIN`
   - `NOSUPERUSER`
   - `NOCREATEDB`
   - `NOCREATEROLE`
   - `NOINHERIT`
   - `NOREPLICATION`
   - `NOBYPASSRLS`
4. Added a sandbox-only registered check-key table and policies.
5. Narrowed worker INSERT privileges to explicit columns. The worker can append observations, incidents, and incident events; read only the incident identity/scope/check/fingerprint/repeat metadata required for repeat detection; and update only `last_seen_at` and `occurrence_count`.
6. Temporarily granted the worker role to the database test operator solely to run `SET ROLE` tests, then revoked that membership.

## Results

The sandbox SQL exercise successfully inserted a registered monitor observation, inserted/deduplicated a platform incident, and appended an incident event.

Effective privilege checks returned:

| Check | Result |
| --- | --- |
| Worker can insert `resolved_at` on an incident | Denied |
| Worker can update incident `title` | Denied |
| Worker can delete incident events | Denied |
| Worker is a member of `service_role` | Denied |
| Worker has any unsafe role attributes listed above | Denied |
| Worker can update only repeat metadata columns | Allowed |
| Worker can append an event | Allowed |

The checks for the negative privileges and role attributes returned the expected boolean values. The temporary membership was revoked after testing.

## What this proves

The sandbox's hosted PostgreSQL catalog accepted the monitoring schema and the narrow column-grant/RLS prototype. A database session switched into the restricted role could perform the tested monitoring writes and was denied the tested lifecycle/content/history privileges.

## What this does not prove

- The worker role is still `NOLOGIN`; no dedicated runtime credential has been issued.
- The test used temporary `SET ROLE` membership from the database operator session. It is **not** a real worker-authentication test.
- No Edge Function, external worker process, scheduler, alert delivery, operations UI, desktop heartbeat, or production runtime was deployed.
- No credential issuance, custody, rotation, expiry, or revocation flow was tested.
- No high-volume load, retry storm, worker restart, or end-to-end customer workflow was tested.
- The sandbox-only check registry and policies have not yet been promoted into a reviewed repository migration and CI test.

## Required next gates

1. Add the sandbox registry, exact column grants, and least-privilege role contract to reviewed repository SQL and disposable CI regression coverage.
2. Choose and implement a real worker authentication model that does not rely on the Supabase `service_role` key. Verify it with a real worker session and effective grants.
3. Prove scheduler/worker separation, kill switch, bounded retries, idempotency, credential rotation/revocation, and sanitized alert delivery.
4. Run web/mobile/desktop and tenant-isolation acceptance against the isolated environment.
5. Obtain separate explicit approval before any production migration, secret, scheduler, credential, or deployment change.

## Safety decision

Do not deploy the worker or apply this prototype to production yet. The existing foundation migration grants broad incident UPDATE to `service_role`; that credential must not be handed to Andy. Do not remove existing production service-role grants until all existing application consumers have been audited, because that could break live functionality. The dedicated worker must remain a distinct principal with only the narrow monitoring surface.

PR #128 remains draft/open/unmerged. The live production site and database were not changed during this validation.
