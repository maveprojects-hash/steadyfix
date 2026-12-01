-- Keep quote and invoice design preferences independently configurable per company.
ALTER TABLE public.company_settings
  ADD COLUMN IF NOT EXISTS quote_layout text NOT NULL DEFAULT 'classic'
    CHECK (quote_layout IN ('classic', 'modern', 'minimal', 'bold')),
  ADD COLUMN IF NOT EXISTS invoice_layout text NOT NULL DEFAULT 'classic'
    CHECK (invoice_layout IN ('classic', 'modern', 'minimal', 'bold'));

-- Preserve each company's existing document design when introducing separate defaults.
UPDATE public.company_settings
SET quote_layout = COALESCE(NULLIF(quote_layout, ''), NULLIF(doc_layout, ''), 'classic'),
    invoice_layout = COALESCE(NULLIF(invoice_layout, ''), NULLIF(doc_layout, ''), 'classic');
