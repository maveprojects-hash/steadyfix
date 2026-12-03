# Quote and invoice email delivery

This function renders a fresh PDF on the server from the authenticated user's RLS-scoped invoice or quote, customer record and company document settings, then sends that attachment through Resend. The browser sends document metadata only; client-supplied PDF bytes are rejected.

## Required Supabase function secrets

Configure these in the Supabase project before deploying:

- `RESEND_API_KEY`: Resend API key for the verified sender domain.
- `DOCUMENT_EMAIL_FROM`: verified sender, e.g. `STEADYFIX Billing <billing@example.com>`.

`SUPABASE_URL` and `SUPABASE_ANON_KEY` are supplied by the Supabase Edge Function runtime.

Deploy with:

```sh
supabase secrets set RESEND_API_KEY=... DOCUMENT_EMAIL_FROM="STEADYFIX Billing <billing@example.com>"
supabase functions deploy send-document-email
```

The function uses the caller's JWT for all Supabase reads, so document, customer and company-settings RLS and site access policies remain in force. It additionally checks the company id and requires the recipient to match the saved customer email. It builds the PDF from the server-read document and customer snapshot using `pdf-lib`; the client cannot supply or substitute an attachment. The generated PDF is size-limited before being attached. The Resend idempotency key is the SHA-256 digest of the complete canonical provider request (sender, recipient, subject, body and exact attachment bytes), so retries only deduplicate identical email requests. CI type-checks the Edge Function and tests PDF validity and multi-page pagination.

A provider-accepted response means Resend accepted the message; it does not guarantee inbox delivery. Verify the provider event/delivery status and a received attachment in the configured mailbox before marking production email acceptance complete.
