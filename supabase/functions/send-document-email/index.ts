import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
const env = (name: string) => (Deno.env.get(name) ?? "").trim();
const MAX_REQUEST_BYTES = 13_000_000;

async function readJsonBody(request: Request): Promise<Record<string, unknown>> {
  const declaredLength = Number(request.headers.get("content-length") ?? 0);
  if (Number.isFinite(declaredLength) && declaredLength > MAX_REQUEST_BYTES) {
    throw new Error("Request body is too large");
  }
  if (!request.body) throw new Error("Request body is required");
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > MAX_REQUEST_BYTES) {
      await reader.cancel();
      throw new Error("Request body is too large");
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  const parsed: unknown = JSON.parse(new TextDecoder().decode(bytes));
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("JSON body must be an object");
  }
  return parsed as Record<string, unknown>;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json({ error: "Authentication required" }, 401);

  const supabaseUrl = env("SUPABASE_URL");
  const anonKey = env("SUPABASE_ANON_KEY");
  const resendKey = env("RESEND_API_KEY");
  const from = env("DOCUMENT_EMAIL_FROM");
  if (!supabaseUrl || !anonKey) return json({ error: "Supabase function configuration is incomplete" }, 500);
  if (!resendKey || !from) return json({ error: "Document email is not configured. Set RESEND_API_KEY and DOCUMENT_EMAIL_FROM." }, 503);

  let body: Record<string, unknown>;
  try {
    body = await readJsonBody(request);
  } catch (error) {
    const message = error instanceof Error ? error.message : "Invalid JSON body";
    if (message === "Request body is too large") return json({ error: message }, 413);
    return json({ error: "Invalid JSON body" }, 400);
  }
  const documentId = String(body.document_id ?? "");
  const requestedSiteId = body.site_id == null ? null : String(body.site_id);
  const recipient = String(body.recipient ?? "").trim().toLowerCase();
  const subject = String(body.subject ?? "").trim().slice(0, 180);
  const message = String(body.text ?? "").trim().slice(0, 5000);
  const filename = String(body.filename ?? "STEADYFIX-document.pdf").replace(/[^a-zA-Z0-9._-]/g, "_").slice(0, 120);
  const encoded = String(body.pdf_base64 ?? "");
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(documentId)) return json({ error: "A valid document id is required" }, 400);
  if (requestedSiteId !== null && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(requestedSiteId)) return json({ error: "A valid site id is required" }, 400);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(recipient)) return json({ error: "A valid recipient email is required" }, 400);
  if (!subject || !message) return json({ error: "Email subject and message are required" }, 400);
  if (!encoded || encoded.length > 12_000_000) return json({ error: "PDF attachment is missing or too large" }, 400);

  let pdf: Uint8Array;
  try {
    const binary = atob(encoded);
    pdf = Uint8Array.from(binary, (character) => character.charCodeAt(0));
  } catch { return json({ error: "PDF attachment is not valid base64" }, 400); }
  if (pdf.byteLength < 1500 || pdf.byteLength > 8_000_000 ||
      new TextDecoder().decode(pdf.slice(0, 5)) !== "%PDF-") {
    return json({ error: "Attachment is not a valid PDF or exceeds the 8 MB limit" }, 400);
  }

  const supabase = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await supabase.auth.getUser();
  if (authError || !authData.user) return json({ error: "Invalid or expired session" }, 401);

  const { data: profile, error: profileError } = await supabase
    .from("profiles").select("company_id,active,role").eq("id", authData.user.id).maybeSingle();
  if (profileError || !profile?.company_id || profile.active === false) return json({ error: "Active company profile not found" }, 403);
  if (!["owner", "manager"].includes(profile.role)) return json({ error: "Only company owners and managers can email financial documents" }, 403);

  // User-scoped queries deliberately retain the application's RLS and site-access checks.
  let documentQuery = supabase
    .from("documents").select("id,company_id,site_id,kind,number,customer_id")
    .eq("id", documentId).eq("company_id", profile.company_id).in("kind", ["quote", "invoice"]);
  documentQuery = requestedSiteId === null
    ? documentQuery.is("site_id", null)
    : documentQuery.eq("site_id", requestedSiteId);
  const { data: document, error: documentError } = await documentQuery.maybeSingle();
  if (documentError || !document) return json({ error: "Document unavailable for this company or selected site" }, 404);
  const { data: siteAllowed, error: siteError } = await supabase.rpc("auth_site_ok", { sid: document.site_id });
  if (siteError || siteAllowed !== true) return json({ error: "You do not have access to this document site" }, 403);

  const { data: customer, error: customerError } = await supabase
    .from("customers").select("email").eq("id", document.customer_id)
    .eq("company_id", profile.company_id).maybeSingle();
  if (customerError || !customer?.email || String(customer.email).trim().toLowerCase() !== recipient) {
    return json({ error: "Recipient must match the email address saved on this document's customer record" }, 403);
  }

  const pdfBase64 = btoa(Array.from(pdf, (byte) => String.fromCharCode(byte)).join(""));
  const idempotencyDigest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(
    [document.id, recipient, filename, pdfBase64].join("|"),
  ));
  const idempotencyKey = Array.from(new Uint8Array(idempotencyDigest), (byte) => byte.toString(16).padStart(2, "0")).join("");

  const providerResponse = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${resendKey}`,
      "Content-Type": "application/json",
      "Idempotency-Key": idempotencyKey,
    },
    body: JSON.stringify({
      from,
      to: [recipient],
      subject,
      text: message,
      attachments: [{ filename, content: pdfBase64 }],
    }),
  });
  const providerBody = await providerResponse.json().catch(() => ({}));
  if (!providerResponse.ok) {
    console.error("Resend document email failed", providerResponse.status, providerBody);
    return json({ error: "The email provider rejected the message. Check the sender domain and provider configuration." }, 502);
  }
  return json({ sent: true, provider_id: providerBody.id ?? null });
});
