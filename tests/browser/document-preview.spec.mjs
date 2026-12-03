import { test, expect } from '@playwright/test';
import fs from 'node:fs/promises';
import path from 'node:path';

const root = process.cwd();
const source = await fs.readFile(path.join(root, 'maintdesk_app.html'), 'utf8');

function makeHarness() {
  let html = source;
  html = html.replace(
    /<script src="https:\/\/cdn\.jsdelivr\.net\/npm\/@supabase\/supabase-js@2\/dist\/umd\/supabase\.min\.js"><\/script>/,
    '<script>window.supabase={createClient:()=>({})};</script>',
  );
  html = html.replace('<script src="communication.js"></script>', '');
  html = html.replace(/<script src="industry_workspaces\.js(?:\?[^\"]*)?"><\/script>/, '');
  html = html.replace(
    /aiInit\(\);\s*boot\(\);\s*intro\(\);/,
    'window.__SF_TEST_API__={docHtml,ovl,shareHtml,buildDocumentPdfBlob,recordInvoicePayment,showInvoicePayments,setCompany(v){CS=v;CO=v.label||"STEADYFIX Browser QA";},setPaymentContext({invoice,companyId,siteId,client}){DOCS=[invoice];me={company_id:companyId};site=siteId;Object.assign(sb,client);window.draw=async()=>{window.__sfDrawCount=(window.__sfDrawCount||0)+1};}};',
  );
  if (!html.includes('window.__SF_TEST_API__')) {
    throw new Error('Could not create document-renderer browser harness from maintdesk_app.html');
  }
  return html;
}

const harness = makeHarness();
const company = {
  label: 'STEADYFIX Browser QA',
  subtitle: 'Document rendering acceptance',
  address: '12 Main Road, Cape Town',
  phone: '+27 21 555 0100',
  email: 'billing@example.test',
  currency: 'ZAR',
  doc_color: '#1f5f8b',
  doc_layout: 'classic',
  tax_rate: 15,
  terms: 'Payment due within 30 days.',
};
const customer = {
  name: 'Browser Test Customer',
  contact_person: 'QA Contact',
  address: 'PO Box 123, Cape Town',
  physical_address: '45 Long Street, Cape Town',
  email: 'qa-customer@example.test',
  phone: '+27 21 555 0199',
};
const invoice = {
  kind: 'invoice',
  number: 'INV-BROWSER-001',
  reference: 'Browser acceptance fixture',
  issue_date: '2026-11-24',
  due_date: '2026-12-24',
  sales_rep: 'QA Runner',
  discount_pct: 0,
  paid_amount: 0,
  vat_rate: 15,
  customer_name: customer.name,
  lines: [
    { d: 'Preventive maintenance service and inspection', q: 2, p: 1250, x: 0 },
    { d: 'Replacement filters and consumables', q: 3, p: 85, x: 0 },
    { d: 'Detailed follow-up report with recommendations', q: 1, p: 450, x: 0 },
  ],
  notes: 'Generated in Chromium for the STEADYFIX document acceptance test.',
};
const quote = {
  ...invoice,
  kind: 'quote',
  number: 'QUO-BROWSER-001',
  due_date: '2026-12-08',
  notes: 'This quotation is valid for fourteen days.',
};

async function loadHarness(page, viewport) {
  await page.setViewportSize(viewport);
  await page.setContent(harness, { waitUntil: 'load' });
  await page.evaluate(companyData => window.__SF_TEST_API__.setCompany(companyData), company);
  await page.waitForFunction(() => !!window.__SF_TEST_API__?.docHtml);
}

async function previewMetrics(page, doc, layout) {
  await page.evaluate(({ docData, layoutName, customerData, color }) => {
    const html = window.__SF_TEST_API__.docHtml(docData, customerData, {
      layout: layoutName,
      color,
    });
    window.__SF_TEST_API__.ovl(html);
  }, { docData: doc, layoutName: layout, customerData: customer, color: company.doc_color });
  await page.locator('#pv .dx').waitFor();
  return page.evaluate(() => {
    const overlay = document.querySelector('#pv');
    const paper = overlay?.querySelector('.dx');
    const content = overlay?.querySelector('div[style*="overflow-x:auto"]');
    return {
      viewport: window.innerWidth,
      overlayWidth: overlay?.clientWidth || 0,
      overlayScrollWidth: overlay?.scrollWidth || 0,
      paperWidth: paper?.clientWidth || 0,
      paperScrollWidth: paper?.scrollWidth || 0,
      contentWidth: content?.clientWidth || 0,
      contentScrollWidth: content?.scrollWidth || 0,
      itemRows: Array.from(paper?.querySelectorAll('.dxt2 tr:not(:first-child)') || []).map(row => ({
        display: getComputedStyle(row).display,
        labels: Array.from(row.querySelectorAll('td')).map(cell => cell.dataset.label),
      })),
      partyCards: Array.from(paper?.querySelector('.dx-party-grid')?.children || []).map(card => {
        const rect = card.getBoundingClientRect();
        return { width: rect.width, top: rect.top, clientWidth: card.clientWidth, scrollWidth: card.scrollWidth };
      }),
      detailLabels: Array.from(paper?.querySelector('.dx-party-grid .dxm')?.querySelectorAll('tr td:first-child') || []).map(cell => {
        const range = document.createRange();
        range.selectNodeContents(cell);
        const textRects = Array.from(range.getClientRects()).filter(rect => rect.width > 0 && rect.height > 0);
        return { text: cell.innerText, width: cell.getBoundingClientRect().width, lineCount: textRects.length };
      }),
      text: paper?.innerText || '',
    };
  });
}

test('quote and invoice previews remain readable at phone and desktop widths in every layout', async ({ page }) => {
  await loadHarness(page, { width: 390, height: 844 });
  const layouts = ['classic', 'modern', 'minimal', 'bold'];

  for (const [kind, doc] of [['invoice', invoice], ['quote', quote]]) {
    for (const layout of layouts) {
      const mobile = await previewMetrics(page, doc, layout);
      expect(mobile.text).toContain(doc.number);
      expect(mobile.text).toContain(customer.name);
      expect(mobile.text).toContain(company.label);
      for (const line of doc.lines) expect(mobile.text).toContain(line.d);
      expect(mobile.paperWidth).toBeGreaterThan(300);
      expect(mobile.paperScrollWidth).toBeLessThanOrEqual(mobile.paperWidth + 2);
      expect(mobile.contentScrollWidth).toBeLessThanOrEqual(mobile.contentWidth + 2);
      expect(mobile.overlayScrollWidth).toBeLessThanOrEqual(mobile.viewport + 2);
      expect(mobile.itemRows).toHaveLength(doc.lines.length);
      expect(mobile.itemRows.every(row => row.display === 'grid')).toBeTruthy();
      expect(mobile.itemRows[0].labels.some(label => /^(qty|quantity)$/i.test(label))).toBeTruthy();
      if (layout !== 'classic') {
        expect(mobile.partyCards).toHaveLength(3);
        expect(mobile.partyCards.every(card => card.width >= mobile.paperWidth * 0.82)).toBeTruthy();
        expect(mobile.partyCards.every(card => card.scrollWidth <= card.clientWidth + 2)).toBeTruthy();
        expect(mobile.partyCards[1].top).toBeGreaterThan(mobile.partyCards[0].top + 30);
        expect(mobile.partyCards[2].top).toBeGreaterThan(mobile.partyCards[1].top + 30);
        expect(mobile.detailLabels.length).toBeGreaterThan(0);
        expect(mobile.detailLabels.every(label => label.width >= 60 && label.lineCount === 1)).toBeTruthy();
      }

      await fs.mkdir(path.join(root, 'test-results'), { recursive: true });
      await page.screenshot({
        path: path.join(root, 'test-results', `${kind}-preview-${layout}-mobile.png`),
        fullPage: true,
      });
    }
  }

  await page.setViewportSize({ width: 1365, height: 900 });
  for (const [kind, doc] of [['invoice', invoice], ['quote', quote]]) {
    for (const layout of layouts) {
      const desktop = await previewMetrics(page, doc, layout);
      expect(desktop.text).toContain(doc.number);
      expect(desktop.text).toContain(customer.name);
      expect(desktop.text).toContain(company.label);
      for (const line of doc.lines) expect(desktop.text).toContain(line.d);
      expect(desktop.paperWidth).toBeGreaterThanOrEqual(780);
      expect(desktop.paperScrollWidth).toBeLessThanOrEqual(desktop.paperWidth + 2);
      expect(desktop.contentScrollWidth).toBeLessThanOrEqual(desktop.contentWidth + 2);
      expect(desktop.overlayScrollWidth).toBeLessThanOrEqual(desktop.viewport + 2);
      expect(desktop.itemRows).toHaveLength(doc.lines.length);
      if (layout !== 'classic') {
        expect(desktop.partyCards).toHaveLength(3);
        expect(desktop.partyCards.every(card => card.width > 160)).toBeTruthy();
        const partyTops = desktop.partyCards.map(card => card.top);
        expect(Math.max(...partyTops) - Math.min(...partyTops)).toBeLessThan(10);
        expect(desktop.detailLabels.length).toBeGreaterThan(0);
        expect(desktop.detailLabels.every(label => label.width >= 60 && label.lineCount === 1)).toBeTruthy();
      }
      await page.screenshot({
        path: path.join(root, 'test-results', `${kind}-preview-${layout}-desktop.png`),
        fullPage: true,
      });
    }
  }
});

test('invoice payment recording and history are tenant/site scoped on phone and desktop', async ({ page }) => {
  const companyId = 'company-qa';
  const invoice = {
    id: 'invoice-qa', kind: 'invoice', company_id: companyId, site_id: 'site-qa',
    number: 'INV-PAY-QA-001', total: 1000, paid_amount: 250, status: 'partial',
  };
  await page.setViewportSize({ width: 390, height: 844 });
  await page.setContent(harness, { waitUntil: 'load' });
  await page.evaluate(() => {
    window.__sfPromptValues = ['125.50', 'bank_transfer', '2026-12-02', 'BANK-REF-42', 'Deposit'];
    window.__sfAlerts = [];
    // page.setContent uses an opaque about:blank origin; production runs on HTTPS.
    // Supply deterministic Web Crypto primitives so the real retry path is exercised here.
    Object.defineProperty(window.crypto, 'subtle', { configurable: true, value: { digest: async () => new Uint8Array(32).buffer } });
    Object.defineProperty(window.crypto, 'randomUUID', { configurable: true, value: () => 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' });
    window.prompt = () => window.__sfPromptValues.shift() ?? '';
    window.alert = message => window.__sfAlerts.push(String(message));
  });
  await page.evaluate(({ invoiceData, company }) => {
    window.__sfRpcCalls = [];
    window.__sfFailFirst = true;
    const client = {
      rpc: async (name, payload) => {
        window.__sfRpcCalls.push({ name, payload });
        if (window.__sfFailFirst) {
          window.__sfFailFirst = false;
          return { data: null, error: { message: 'Network timeout; result unknown' } };
        }
        return { data: { payment_id: 'payment-qa', paid_amount: 375.5, balance_due: 624.5, status: 'partial' }, error: null };
      },
      from: table => {
        const filters = [];
        const query = {
          select(value) { this.selected = value; return this; },
          eq(key, value) { filters.push(['eq', key, value]); return this; },
          is(key, value) { filters.push(['is', key, value]); return this; },
          order: async (key, options) => {
            window.__sfHistoryQuery = { table, selected: query.selected, filters, order: [key, options] };
            return { data: [{ id: 'payment-qa', amount: 125.5, payment_method: 'bank_transfer', reference: 'BANK-REF-42', note: 'Deposit', paid_at: '2026-12-02T10:00:00Z' }], error: null };
          },
        };
        return query;
      },
    };
    window.__SF_TEST_API__._historyClient = { from: client.from };
    window.__SF_TEST_API__.setPaymentContext({ invoice: invoiceData, companyId: company, siteId: 'site-qa', client });
  }, { invoiceData: invoice, company: companyId });

  await page.evaluate(() => window.__SF_TEST_API__.recordInvoicePayment('invoice-qa'));
  let rpcCalls = await page.evaluate(() => window.__sfRpcCalls);
  expect(rpcCalls).toHaveLength(1);
  expect(rpcCalls[0].name).toBe('record_invoice_payment');
  expect(rpcCalls[0].payload).toMatchObject({
    p_invoice_id: 'invoice-qa', p_amount: 125.5, p_payment_method: 'bank_transfer',
    p_reference: 'BANK-REF-42', p_note: 'Deposit', p_paid_at: '2026-12-02T12:00:00.000Z',
  });
  expect(rpcCalls[0].payload.p_idempotency_key).toMatch(/^[0-9a-f-]{36}$/i);
  const retryKey = rpcCalls[0].payload.p_idempotency_key;
  expect((await page.evaluate(() => window.__sfAlerts)).join(' ')).toContain('retry with the same payment details');

  await page.evaluate(() => {
    window.__sfPromptValues = ['125.50', 'bank_transfer', '2026-12-02', 'BANK-REF-42', 'Deposit'];
  });
  await page.evaluate(() => window.__SF_TEST_API__.recordInvoicePayment('invoice-qa'));
  rpcCalls = await page.evaluate(() => window.__sfRpcCalls);
  expect(rpcCalls).toHaveLength(2);
  expect(rpcCalls[1].payload.p_idempotency_key).toBe(retryKey);
  expect(await page.evaluate(() => window.__sfDrawCount)).toBe(1);

  await page.evaluate(() => window.__SF_TEST_API__.showInvoicePayments('invoice-qa'));
  const history = await page.evaluate(() => window.__sfHistoryQuery);
  expect(history.table).toBe('invoice_payments');
  expect(history.filters).toContainEqual(['eq', 'company_id', companyId]);
  expect(history.filters).toContainEqual(['eq', 'site_id', 'site-qa']);
  await expect(page.locator('#pv')).toContainText('Payment history · INV-PAY-QA-001');
  await expect(page.locator('#pv')).toContainText('BANK-REF-42');
  await expect(page.locator('#pv')).toContainText('Deposit');

  const nullSiteInvoice = { ...invoice, id: 'invoice-null-site', site_id: null };
  await page.evaluate(({ invoiceData, company }) => {
    window.__SF_TEST_API__.setPaymentContext({ invoice: invoiceData, companyId: company, siteId: null, client: window.__SF_TEST_API__._historyClient });
  }, { invoiceData: nullSiteInvoice, company: companyId });
  await page.evaluate(() => window.__SF_TEST_API__.showInvoicePayments('invoice-null-site'));
  const nullHistory = await page.evaluate(() => window.__sfHistoryQuery);
  expect(nullHistory.filters).toContainEqual(['is', 'site_id', null]);
  expect(nullHistory.filters).not.toContainEqual(['eq', 'site_id', null]);

  const mobileOverlay = await page.locator('#pv').evaluate(el => ({ width: el.clientWidth, scrollWidth: el.scrollWidth }));
  expect(mobileOverlay.width).toBe(390);
  expect(mobileOverlay.scrollWidth).toBeLessThanOrEqual(mobileOverlay.width + 2);

  await page.setViewportSize({ width: 1365, height: 900 });
  const overlay = await page.locator('#pv').evaluate(el => ({ width: el.clientWidth, scrollWidth: el.scrollWidth }));
  expect(overlay.width).toBeGreaterThan(1000);
  expect(overlay.scrollWidth).toBeLessThanOrEqual(overlay.width + 2);
});

test('PDF download and mocked Web Share API handoff contain a rendered non-blank page', async ({ page }) => {
  await loadHarness(page, { width: 390, height: 844 });
  await fs.mkdir(path.join(root, 'test-results'), { recursive: true });
  await page.route('https://cdnjs.cloudflare.com/ajax/libs/html2pdf.js/0.10.1/html2pdf.bundle.min.js', route => route.fulfill({
    path: path.join(root, 'node_modules/html2pdf.js/dist/html2pdf.bundle.min.js'),
    contentType: 'application/javascript',
  }));
  await page.addScriptTag({ path: path.join(root, 'node_modules/pdfjs-dist/build/pdf.min.js') });
  const pdfWorkerSource = await fs.readFile(path.join(root, 'node_modules/pdfjs-dist/build/pdf.worker.min.js'), 'utf8');
  await page.evaluate(workerSource => {
    const workerBlob = new Blob([workerSource], { type: 'text/javascript' });
    window.pdfjsLib.GlobalWorkerOptions.workerSrc = URL.createObjectURL(workerBlob);
    Object.defineProperty(navigator, 'share', { configurable: true, value: undefined });
    Object.defineProperty(navigator, 'canShare', { configurable: true, value: undefined });
  }, pdfWorkerSource);
  await page.evaluate(() => { window.print = () => {}; });
  page.on('dialog', dialog => dialog.accept());

  const invoiceHtml = await page.evaluate(({ docData, customerData, color }) =>
    window.__SF_TEST_API__.docHtml(docData, customerData, { layout: 'classic', color }),
  { docData: invoice, customerData: customer, color: company.doc_color });
  const emailPdf = await page.evaluate(async html => {
    const blob = await window.__SF_TEST_API__.buildDocumentPdfBlob(html);
    const bytes = new Uint8Array(await blob.arrayBuffer());
    let binary = '';
    for (let i = 0; i < bytes.length; i += 0x8000) {
      binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    }
    return { size: blob.size, header: await blob.slice(0, 5).text(), base64: btoa(binary) };
  }, invoiceHtml);
  expect(emailPdf.header).toBe('%PDF-');
  expect(emailPdf.size).toBeGreaterThan(1500);

  // Reproduce the original 18 November renderer: it positioned the capture node
  // 10,000px off-screen and passed the wrapper directly to html2pdf without
  // waiting for layout/assets or checking rendered page pixels.
  const legacyPdf = await page.evaluate(async html => {
    const el = document.createElement('div');
    el.style.cssText = 'position:fixed;left:-10000px;top:0;width:794px;background:#fff';
    el.innerHTML = html;
    document.body.appendChild(el);
    try {
      const blob = await window.html2pdf().set({
        margin: 0,
        image: { type: 'jpeg', quality: .96 },
        html2canvas: { scale: 2, useCORS: true, backgroundColor: '#ffffff' },
        jsPDF: { unit: 'mm', format: 'a4', orientation: 'portrait' },
      }).from(el).outputPdf('blob');
      const bytes = new Uint8Array(await blob.arrayBuffer());
      let binary = '';
      for (let i = 0; i < bytes.length; i += 0x8000) {
        binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      }
      return { size: blob.size, base64: btoa(binary) };
    } finally {
      el.remove();
    }
  }, invoiceHtml);

  const inspectPdf = async base64 => page.evaluate(async encoded => {
    try {
      const raw = atob(encoded);
      const data = new Uint8Array(raw.length);
      for (let i = 0; i < raw.length; i++) data[i] = raw.charCodeAt(i);
      const pdf = await window.pdfjsLib.getDocument({ data }).promise;
      const metrics = [];
      const pageImages = [];
      for (let pageNumber = 1; pageNumber <= pdf.numPages; pageNumber++) {
        const pdfPage = await pdf.getPage(pageNumber);
        const viewport = pdfPage.getViewport({ scale: 1 });
        const canvas = document.createElement('canvas');
        canvas.width = Math.ceil(viewport.width);
        canvas.height = Math.ceil(viewport.height);
        const context = canvas.getContext('2d', { willReadFrequently: true });
        await pdfPage.render({ canvasContext: context, viewport }).promise;
        const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
        let nonWhite = 0;
        for (let i = 0; i < pixels.length; i += 4) {
          if (pixels[i] < 245 || pixels[i + 1] < 245 || pixels[i + 2] < 245) nonWhite++;
        }
        metrics.push({
          width: viewport.width,
          height: viewport.height,
          nonWhiteRatio: nonWhite / (canvas.width * canvas.height),
        });
        if (pageNumber === 1) pageImages.push(canvas.toDataURL('image/png').split(',')[1]);
      }
      return { pages: pdf.numPages, metrics, pageImages };
    } catch (error) {
      return { parseError: String(error) };
    }
  }, base64);

  const legacyRendered = await inspectPdf(legacyPdf.base64);
  expect(legacyRendered.pageImages).toHaveLength(1);
  await fs.writeFile(path.join(root, 'test-results', 'legacy-blank-pdf-page.png'), Buffer.from(legacyRendered.pageImages[0], 'base64'));
  console.log('LEGACY_PDF_RENDER_EVIDENCE', JSON.stringify({ size: legacyPdf.size, ...legacyRendered, pageImages: undefined }));
  expect(
    legacyRendered.parseError || legacyRendered.metrics?.[0]?.nonWhiteRatio <= 0.01,
    'The original off-screen renderer should reproduce its blank/unreadable PDF failure',
  ).toBeTruthy();

  const emailRendered = await inspectPdf(emailPdf.base64);
  expect(emailRendered.pageImages).toHaveLength(1);
  await fs.writeFile(path.join(root, 'test-results', 'invoice-pdf-email-page.png'), Buffer.from(emailRendered.pageImages[0], 'base64'));
  console.log('EMAIL_PDF_RENDER_EVIDENCE', JSON.stringify({ ...emailRendered, pageImages: undefined }));
  expect(emailRendered.parseError).toBeUndefined();
  expect(emailRendered.pages).toBeGreaterThanOrEqual(1);
  for (const pageMetric of emailRendered.metrics) {
    expect(pageMetric.width).toBeGreaterThan(500);
    expect(pageMetric.height).toBeGreaterThan(700);
    expect(pageMetric.nonWhiteRatio).toBeGreaterThan(0.01);
  }

  const [download] = await Promise.all([
    page.waitForEvent('download'),
    page.evaluate(({ html, to }) => window.__SF_TEST_API__.shareHtml(
      html,
      'Invoice_INV-BROWSER-001',
      'Invoice INV-BROWSER-001',
      'Please find the invoice attached.',
      to,
    ), { html: invoiceHtml, to: customer.email }),
  ]);

  expect(download.suggestedFilename()).toBe('Invoice_INV-BROWSER-001.pdf');
  const downloadPath = await download.path();
  expect(downloadPath).toBeTruthy();
  const pdfBytes = await fs.readFile(downloadPath);
  expect(pdfBytes.subarray(0, 5).toString()).toBe('%PDF-');
  expect(pdfBytes.byteLength).toBeGreaterThan(1500);

  const rendered = await inspectPdf(pdfBytes.toString('base64'));
  await fs.writeFile(path.join(root, 'test-results', 'invoice-pdf-download-page.png'), Buffer.from(rendered.pageImages[0], 'base64'));
  console.log('PDF_DOWNLOAD_RENDER_EVIDENCE', JSON.stringify({ ...rendered, pageImages: undefined }));
  expect(rendered.parseError).toBeUndefined();
  expect(rendered.pages).toBeGreaterThanOrEqual(1);
  expect(rendered.metrics.length).toBe(rendered.pages);
  for (const pageMetric of rendered.metrics) {
    expect(pageMetric.width).toBeGreaterThan(500);
    expect(pageMetric.height).toBeGreaterThan(700);
    expect(pageMetric.nonWhiteRatio).toBeGreaterThan(0.01);
  }
  expect(rendered.pageImages).toHaveLength(1);

  await page.evaluate(() => {
    window.__sfNativeShare = null;
    Object.defineProperty(navigator, 'share', {
      configurable: true,
      value: async payload => {
        window.__sfNativeShare = {
          title: payload.title,
          text: payload.text,
          files: Array.from(payload.files || []).map(file => ({
            name: file.name,
            type: file.type,
            size: file.size,
          })),
        };
      },
    });
    Object.defineProperty(navigator, 'canShare', {
      configurable: true,
      value: payload => !!payload?.files?.length,
    });
  });

  const quoteHtml = await page.evaluate(({ docData, customerData, color }) =>
    window.__SF_TEST_API__.docHtml(docData, customerData, { layout: 'modern', color }),
  { docData: quote, customerData: customer, color: company.doc_color });

  await page.evaluate(({ html, to }) => window.__SF_TEST_API__.shareHtml(
    html,
    'Quote_QUO-BROWSER-001',
    'Quote QUO-BROWSER-001',
    'Please review this quotation.',
    to,
  ), { html: quoteHtml, to: customer.email });

  const shared = await page.evaluate(() => window.__sfNativeShare);
  expect(shared?.title).toBe('Quote QUO-BROWSER-001');
  expect(shared?.files).toHaveLength(1);
  expect(shared.files[0].name).toBe('Quote_QUO-BROWSER-001.pdf');
  expect(shared.files[0].type).toBe('application/pdf');
  expect(shared.files[0].size).toBeGreaterThan(1500);
});
