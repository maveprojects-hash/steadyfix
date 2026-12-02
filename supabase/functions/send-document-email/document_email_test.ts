import { PDFDocument } from "npm:pdf-lib@1.17.1";
import { renderDocumentPdf } from "../supabase/functions/send-document-email/index.ts";

Deno.test("email PDF is rendered from authorised document data and opens as a valid PDF", async () => {
  const document = {
    kind: "invoice",
    number: "INV-TEST-100",
    issue_date: "2026-12-02",
    due_date: "2026-12-31",
    reference: "MAINT-REF-100",
    sales_rep: "Acceptance Tester",
    currency: "R",
    vat_rate: 15,
    discount_pct: 5,
    total: 1092.50,
    paid_amount: 250,
    lines: [
      { d: "Preventive maintenance and service labour", q: 2, p: 350, x: 0 },
      { d: "Replacement filter and consumables", q: 1, p: 500, x: 10 },
    ],
    notes: "Please use the invoice number as your payment reference.",
  };
  const customer = {
    name: "Example Customer",
    contact_person: "Accounts Payable",
    address: "PO Box 123, Cape Town",
    physical_address: "10 Example Road, Cape Town",
    phone: "021 000 0000",
    email: "accounts@example.test",
    vat_no: "VAT-123",
  };
  const settings = {
    label: "STEADYFIX Test Company",
    subtitle: "Maintenance services",
    address: "Cape Town, South Africa",
    phone: "021 555 0100",
    email: "billing@example.test",
    currency: "R",
    doc_color: "#1B2831",
    bank: "Example Bank | Account 123456",
  };
  const bytes = await renderDocumentPdf(document, customer, settings);
  if (new TextDecoder().decode(bytes.slice(0, 5)) !== "%PDF-") {
    throw new Error("Renderer did not return a PDF signature");
  }
  const parsed = await PDFDocument.load(bytes);
  if (parsed.getTitle() !== "INVOICE INV-TEST-100") {
    throw new Error("PDF title does not match the authorised invoice");
  }
  if (parsed.getPageCount() !== 1) {
    throw new Error("Short invoice should render as one page");
  }
});

Deno.test("email PDF renderer paginates long invoice line items", async () => {
  const lines = Array.from({ length: 85 }, (_, index) => ({
    d: "Maintenance item " + (index + 1) + " with replacement parts and service detail",
    q: 1,
    p: 10,
    x: 0,
  }));
  const bytes = await renderDocumentPdf({
    kind: "invoice",
    number: "INV-MULTI-PAGE",
    currency: "R",
    vat_rate: 15,
    discount_pct: 0,
    total: 977.50,
    paid_amount: 0,
    lines,
  }, { name: "Long invoice test" }, { label: "STEADYFIX" });
  const parsed = await PDFDocument.load(bytes);
  if (parsed.getPageCount() < 2) {
    throw new Error("Long invoice did not paginate");
  }
  for (const page of parsed.getPages()) {
    const size = page.getSize();
    if (size.width < 590 || size.height < 840) throw new Error("Unexpected PDF page dimensions");
  }
});
