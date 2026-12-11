import { createClient } from "npm:@supabase/supabase-js@2";

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });

async function matchesSecret(candidate: string, expected: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [left, right] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(candidate)),
    crypto.subtle.digest("SHA-256", encoder.encode(expected)),
  ]);
  const a = new Uint8Array(left);
  const b = new Uint8Array(right);
  let difference = 0;
  for (let i = 0; i < a.length; i += 1) difference |= a[i] ^ b[i];
  return difference === 0;
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") {
    return json(405, { error: "method_not_allowed" });
  }

  const expectedSecret = Deno.env.get("ANDY_MONITOR_TRIGGER_SECRET");
  const suppliedSecret = request.headers.get("x-andy-monitor-secret") ?? "";
  if (!expectedSecret || !(await matchesSecret(suppliedSecret, expectedSecret))) {
    return json(401, { error: "unauthorized" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return json(503, { error: "monitor_not_configured" });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // A read probe checks that the API and monitoring table are reachable.
  // A failed probe is returned as degraded; no false "healthy" record is written.
  const probe = await admin
    .from("andy_monitor_checks")
    .select("id")
    .limit(1);

  if (probe.error) {
    return json(503, {
      status: "degraded",
      check: "db-connectivity",
      error: "database_probe_failed",
    });
  }

  const dbRecord = await admin.rpc("andy_record_monitor_check", {
    p_check_key: "db-connectivity",
    p_status: "healthy",
    p_summary: "Supabase API read probe succeeded.",
  });

  if (dbRecord.error) {
    return json(503, {
      status: "degraded",
      check: "db-connectivity",
      error: "monitor_record_failed",
    });
  }

  // No provider-accepted email/PDF probe exists yet. Explicitly record unknown,
  // never healthy, until the real delivery provider acceptance test is wired in.
  const deliveryRecord = await admin.rpc("andy_record_monitor_check", {
    p_check_key: "document-delivery",
    p_status: "unknown",
    p_summary: "Provider-accepted email and PDF attachment probe is not configured.",
  });

  if (deliveryRecord.error) {
    return json(503, {
      status: "degraded",
      check: "document-delivery",
      error: "monitor_record_failed",
    });
  }

  return json(200, {
    status: "degraded",
    checks: {
      "db-connectivity": "healthy",
      "document-delivery": "unknown",
    },
  });
});
