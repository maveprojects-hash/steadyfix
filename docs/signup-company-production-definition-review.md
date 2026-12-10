# Production signup_company RPC recovery — 2026-12-10

Status: read-only production definition recovered; canonical migration restoration and end-to-end onboarding tests remain pending. No production or sandbox objects were changed.

## Live definition recovered

The active production project `wqggnimaglsikdusbvuh` was queried read-only for the exact identity signature `public.signup_company(text,text,text)`. PostgreSQL returned:

```sql
CREATE OR REPLACE FUNCTION public.signup_company(p_company text, p_site text, p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid := auth.uid(); cid uuid; sid uuid;
begin
  if uid is null then raise exception 'Not signed in'; end if;
  if exists (select 1 from profiles where id = uid) then raise exception 'Account already set up'; end if;
  insert into companies (name) values (p_company) returning id into cid;
  insert into sites (company_id, name) values (cid, coalesce(nullif(p_site, ''), 'Main site')) returning id into sid;
  insert into profiles (id, company_id, full_name, role) values (uid, cid, p_name, 'owner');
  insert into user_sites (user_id, site_id, company_id) values (uid, sid, cid);
  return cid;
end
$function$;
```

Live catalog metadata:
- Owner: `postgres`.
- `SECURITY DEFINER`: true.
- Function volatility: volatile; parallel safety: unsafe.
- Function configuration: `search_path=public`.
- Effective EXECUTE: `authenticated=true`, `service_role=true`, `anon=false`.
- Explicit ACL: postgres owner, authenticated EXECUTE, service_role EXECUTE; no PUBLIC or anon execute grant.
- The public schema does not grant CREATE to anon, authenticated, or PUBLIC, reducing the immediate object-shadowing risk from the function's `search_path=public`. Keep this schema privilege boundary intact and prefer a hardened, explicitly qualified search path when the function is next deliberately revised.

## Atomic onboarding behavior and database dependencies

The function performs four writes in one PostgreSQL function call/transaction:
1. Create the company and capture its UUID.
2. Create the first site, using `Main site` only when `p_site` is the empty string or NULL.
3. Create the caller's profile as `owner`.
4. Create the caller's `user_sites` membership for that first site.
5. Return the company UUID.

A failure in any write aborts the function call transaction, so the intended company/site/profile/membership sequence is atomic. The function checks for a verified `auth.uid()` and rejects a caller who already has a profile.

The live target tables are owned by postgres and have RLS enabled but not FORCE RLS. The function owner is therefore the table owner and bypasses ordinary RLS for these writes. Relevant live dependencies include:
- `companies`: an AFTER INSERT trigger creates the company's industry profile.
- `profiles`, `sites`, and `user_sites`: company-live-sync triggers broadcast scoped invalidations.
- `profiles.id` references `auth.users(id)`; profile role is constrained to the allowed role set.
- Site and user-site foreign keys enforce company/site/profile relationships.

## Important limitations to test before migration restoration

The recovered implementation is intentionally small and does not itself:
- trim or reject blank company names or owner names;
- normalize whitespace or case;
- validate site name length;
- explicitly set a subscription/trial state or plan;
- save the selected industry profile (the browser does this after the RPC);
- implement idempotency for a network retry after a successful commit.

Do not silently add any of these behaviors while restoring the missing source: they may affect existing onboarding semantics. First inspect the current signup UI validation, table defaults/triggers/constraints, and industry-profile save path, then design tests for both current behavior and any proposed improvement. The browser already treats the returned company UUID as the success signal and avoids blindly retrying company creation.

## Reproducibility finding and next safe steps

The checked-in migration `202611120001_subscription_entitlement_enforcement.sql` revokes PUBLIC/anon execution and grants authenticated execution for this RPC, but contains no function body. The reviewed `steadyfix_fleet_workshop.sql` baseline and repository-wide source search also did not contain the body. This leaves fresh database builds dependent on an undocumented pre-existing function definition.

Recommended next steps:
1. Add a new forward-only migration (do not rewrite historical migrations) that restores the recovered definition and its intended ACLs. Keep it semantically identical initially; any hardening or input validation should be a separately reviewed behavior change.
2. Add a disposable PostgreSQL integration test that creates a test auth user and verifies company, first site, owner profile, user-site membership, returned UUID, and industry-profile trigger behavior.
3. Add negative tests for unauthenticated calls, an already-provisioned user, invalid/missing user identity, and constraint/trigger failure rollback (no partial company or site remains).
4. Exercise empty and NULL site names, blank/NULL company and owner names, and retry-after-success behavior to document the exact existing semantics.
5. Run signup, invite acceptance, industry selection, company/site reads, and app/desktop login browser tests against a production-like disposable schema. Only then consider a production release, with explicit approval.

This recovery closes the question of what the live RPC currently does; it does not yet establish fresh-environment reproducibility or full signup acceptance.

## Environment boundary

Production was inspected read-only. No function, grant, RLS policy, migration, customer record, secret, scheduler, or Edge Function was changed. The PR remains draft/unmerged; no production release is authorized by this review.
