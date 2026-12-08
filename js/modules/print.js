/* مسار | MASAR — محرك الطباعة وتصدير PDF وCSV */
import { num, fmtDate, todayISO } from '../core.js';

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, m => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  }[m]));
}

export function getOrgHeader(app) {
  const org = app?.orgCtx?.active_org;
  const prof = app?.data?.profile || {};
  return {
    name: org?.name || prof.business || 'MASAR | مسار',
    sub: org?.legal_name || prof.name || 'النظام المحاسبي المتكامل',
    phone: org?.phone || '',
    address: org?.address || '',
    tax: org?.tax_number || '',
    currency: org?.base_currency || 'ر.ي',
    footer: org?.invoice_footer || 'كل حساب له مسار واضح'
  };
}

export function amountToArabicWords(amount, currency = 'ريال') {
  const n = Math.floor(Math.abs(Number(amount) || 0));
  const frac = Math.round((Math.abs(Number(amount) || 0) - n) * 100);
  if (n === 0 && frac === 0) return `صفر ${currency} فقط لا غير`;

  const ones = ['', 'واحد', 'اثنان', 'ثلاثة', 'أربعة', 'خمسة', 'ستة', 'سبعة', 'ثمانية', 'تسعة',
    'عشرة', 'أحد عشر', 'اثنا عشر', 'ثلاثة عشر', 'أربعة عشر', 'خمسة عشر', 'ستة عشر', 'سبعة عشر', 'ثمانية عشر', 'تسعة عشر'];
  const tens = ['', '', 'عشرون', 'ثلاثون', 'أربعون', 'خمسون', 'ستون', 'سبعون', 'ثمانون', 'تسعون'];
  const hundreds = ['', 'مائة', 'مائتان', 'ثلاثمائة', 'أربعمائة', 'خمسمائة', 'ستمائة', 'سبعمائة', 'ثمانمائة', 'تسعمائة'];

  function under1000(v) {
    const parts = [];
    const h = Math.floor(v / 100);
    const rem = v % 100;
    if (h) parts.push(hundreds[h]);
    if (rem > 0) {
      if (rem < 20) parts.push(ones[rem]);
      else {
        const u = rem % 10;
        const t = Math.floor(rem / 10);
        if (u) parts.push(`${ones[u]} و${tens[t]}`);
        else parts.push(tens[t]);
      }
    }
    return parts.join(' و');
  }

  const scales = [
    { val: 1_000_000_000, sg: 'مليار', dual: 'ملياران', pl: 'مليارات' },
    { val: 1_000_000, sg: 'مليون', dual: 'مليونان', pl: 'ملايين' },
    { val: 1_000, sg: 'ألف', dual: 'ألفان', pl: 'آلاف' }
  ];

  let rem = n;
  const out = [];
  for (const s of scales) {
    const q = Math.floor(rem / s.val);
    if (q > 0) {
      rem %= s.val;
      if (q === 1) out.push(s.sg);
      else if (q === 2) out.push(s.dual);
      else if (q >= 3 && q <= 10) out.push(`${under1000(q)} ${s.pl}`);
      else out.push(`${under1000(q)} ${s.sg}`);
    }
  }
  if (rem > 0) out.push(under1000(rem));
  const mainText = out.join(' و') || 'صفر';
  return frac > 0
    ? `${mainText} ${currency} و${frac} هللة/فلس فقط لا غير`
    : `${mainText} ${currency} فقط لا غير`;
}

export function printDocument(bodyHtml, { mode = 'a4', title = 'MASAR' } = {}) {
  let stage = document.getElementById('printStage');
  if (!stage) {
    stage = document.createElement('div');
    stage.id = 'printStage';
    document.body.appendChild(stage);
  }
  stage.className = mode === 'thermal' ? 'print-stage thermal' : 'print-stage a4';
  stage.innerHTML = bodyHtml;

  const prevTitle = document.title;
  document.title = title;
  document.body.classList.add('is-printing');
  if (mode === 'thermal') document.body.classList.add('is-thermal');

  const cleanup = () => {
    document.body.classList.remove('is-printing', 'is-thermal');
    document.title = prevTitle;
  };
  window.addEventListener('afterprint', cleanup, { once: true });
  setTimeout(() => window.print(), 60);
}

export function exportTableCSV(filename, headers, rows) {
  const csvRow = cols => cols.map(v => `"${String(v ?? '').replace(/"/g, '""')}"`).join(',');
  const csv = '\uFEFF' + [csvRow(headers), ...rows.map(csvRow)].join('\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = filename;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1500);
}

export function buildStatementPrintHTML(app, st) {
  const org = getOrgHeader(app);
  const p = st.party || {};
  const balLabel = st.closing > 0 ? 'مستحق عليه (مدين)' : st.closing < 0 ? 'مستحق له (دائن)' : 'رصيد متوازن (صفر)';
  const periodLabel = (st.from || st.to)
    ? `من ${st.from ? fmtDate(st.from) : 'البداية'} إلى ${st.to ? fmtDate(st.to) : 'الآن'}`
    : 'كشف شامل لكافة الفترات';

  const rowsHtml = st.rows.map((r, idx) => `
    <tr>
      <td>${idx + 1}</td>
      <td>${esc(fmtDate(r.date))}</td>
      <td>${esc(r.ref || '—')}</td>
      <td>${esc(r.desc || '—')}</td>
      <td class="num debit">${r.debit ? num(r.debit).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '—'}</td>
      <td class="num credit">${r.credit ? num(r.credit).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '—'}</td>
      <td class="num bold">${num(r.running).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</td>
    </tr>`).join('');

  return `
    <div class="doc-sheet">
      <div class="doc-head">
        <div class="doc-brand">
          <img src="./icon-header-96.png" alt="MASAR" class="doc-logo">
          <div>
            <h1>${esc(org.name)}</h1>
            <p>${esc(org.sub)}</p>
            ${org.phone || org.tax ? `<small>${org.phone ? 'هاتف: ' + esc(org.phone) : ''}${org.phone && org.tax ? ' · ' : ''}${org.tax ? 'الرقم الضريبي: ' + esc(org.tax) : ''}</small>` : ''}
          </div>
        </div>
        <div class="doc-meta">
          <div class="doc-title-badge">كشف حساب تفصيلي</div>
          <div>تاريخ الإصدار: <b>${esc(fmtDate(todayISO()))}</b></div>
          <div>الفترة: <b>${esc(periodLabel)}</b></div>
        </div>
      </div>

      <div class="doc-party-box">
        <div><small>اسم الطرف</small><b>${esc(p.name || '—')}</b></div>
        <div><small>التصنيف</small><b>${esc(p.typeLabel || 'عميل / مورد')}</b></div>
        <div><small>الهاتف</small><b>${esc(p.phone || '—')}</b></div>
        <div><small>الحالة</small><b>${esc(balLabel)}</b></div>
      </div>

      <div class="doc-kpis">
        <div class="doc-kpi"><small>الرصيد الافتتاحي</small><b>${num(st.opening).toLocaleString('en-US', { minimumFractionDigits: 2 })} ${esc(org.currency)}</b></div>
        <div class="doc-kpi"><small>إجمالي المدين</small><b class="debit">${num(st.totalDebit).toLocaleString('en-US', { minimumFractionDigits: 2 })} ${esc(org.currency)}</b></div>
        <div class="doc-kpi"><small>إجمالي الدائن</small><b class="credit">${num(st.totalCredit).toLocaleString('en-US', { minimumFractionDigits: 2 })} ${esc(org.currency)}</b></div>
        <div class="doc-kpi highlight"><small>الرصيد الختامي</small><b>${num(Math.abs(st.closing)).toLocaleString('en-US', { minimumFractionDigits: 2 })} ${esc(org.currency)}</b></div>
      </div>

      <table class="doc-table">
        <thead>
          <tr>
            <th>#</th>
            <th>التاريخ</th>
            <th>المرجع</th>
            <th>البيان</th>
            <th>مدين</th>
            <th>دائن</th>
            <th>الرصيد التراكمي</th>
          </tr>
        </thead>
        <tbody>
          ${st.opening !== 0 ? `
            <tr class="opening-row">
              <td>—</td>
              <td>${esc(st.from ? fmtDate(st.from) : '—')}</td>
              <td>افتتاحي</td>
              <td>رصيد ما قبل الفترة</td>
              <td class="num">${st.opening > 0 ? num(st.opening).toLocaleString('en-US', { minimumFractionDigits: 2 }) : '—'}</td>
              <td class="num">${st.opening < 0 ? num(Math.abs(st.opening)).toLocaleString('en-US', { minimumFractionDigits: 2 }) : '—'}</td>
              <td class="num bold">${num(st.opening).toLocaleString('en-US', { minimumFractionDigits: 2 })}</td>
            </tr>` : ''}
          ${rowsHtml || '<tr><td colspan="7" style="text-align:center;padding:18px">لا توجد حركات خلال هذه الفترة.</td></tr>'}
        </tbody>
      </table>

      <div class="doc-words">
        <b>التفقيط:</b> ${esc(amountToArabicWords(st.closing, org.currency))} — <span>(${esc(balLabel)})</span>
      </div>

      <div class="doc-foot">
        <div>توقيع المحاسب / الإدارة: ____________________</div>
        <div>${esc(org.footer)}</div>
        <div>توقيع المستلم / العميل: ____________________</div>
      </div>
    </div>`;
}

export function buildInvoicePrintHTML(app, inv, kind = 'sale', mode = 'a4') {
  const org = getOrgHeader(app);
  const partners = app?.tradeData?.partners || [];
  const partner = partners.find(p => p.id === inv.partner_id);
  const title = kind === 'sale' ? 'فاتورة مبيعات' : 'فاتورة مشتريات';
  const modeMap = { cash: 'نقدي', credit: 'آجل', partial: 'سداد جزئي' };
  const remaining = Math.max(0, num(inv.total_amount) - num(inv.paid_amount));

  if (mode === 'thermal') {
    return `
      <div class="thermal-sheet">
        <div class="th-center">
          <h2>${esc(org.name)}</h2>
          ${org.phone ? `<div>هاتف: ${esc(org.phone)}</div>` : ''}
          ${org.tax ? `<div>ضريبي: ${esc(org.tax)}</div>` : ''}
          <div class="th-sep"></div>
          <b>${title} #${esc(inv.invoice_number)}</b>
          <div>${esc(fmtDate(inv.invoice_date))}</div>
        </div>
        <div class="th-sep"></div>
        <div class="th-row"><span>الطرف:</span><b>${esc(partner?.name || 'عميل نقدي')}</b></div>
        <div class="th-row"><span>الدفع:</span><b>${esc(modeMap[inv.payment_mode] || inv.payment_mode)}</b></div>
        <div class="th-sep"></div>
        <div class="th-row"><span>المجموع الفرعي:</span><b>${num(inv.subtotal ?? inv.total_amount)} ${esc(org.currency)}</b></div>
        <div class="th-row th-total"><span>الإجمالي:</span><b>${num(inv.total_amount)} ${esc(org.currency)}</b></div>
        <div class="th-row"><span>المدفوع:</span><b>${num(inv.paid_amount)} ${esc(org.currency)}</b></div>
        <div class="th-row"><span>المتبقي:</span><b>${remaining} ${esc(org.currency)}</b></div>
        <div class="th-sep"></div>
        <div class="th-center"><small>${esc(org.footer)}</small></div>
      </div>`;
  }

  return `
    <div class="doc-sheet">
      <div class="doc-head">
        <div class="doc-brand">
          <img src="./icon-header-96.png" alt="MASAR" class="doc-logo">
          <div><h1>${esc(org.name)}</h1><p>${esc(org.sub)}</p></div>
        </div>
        <div class="doc-meta">
          <div class="doc-title-badge">${title}</div>
          <div>رقم الفاتورة: <b>${esc(inv.invoice_number)}</b></div>
          <div>التاريخ: <b>${esc(fmtDate(inv.invoice_date))}</b></div>
        </div>
      </div>
      <div class="doc-party-box">
        <div><small>${kind === 'sale' ? 'العميل' : 'المورد'}</small><b>${esc(partner?.name || 'عميل نقدي عام')}</b></div>
        <div><small>طريقة الدفع</small><b>${esc(modeMap[inv.payment_mode] || inv.payment_mode)}</b></div>
        <div><small>الحالة</small><b>${esc(inv.status === 'posted' ? 'مرحّلة ومعتمدة' : 'مسودة')}</b></div>
      </div>
      <div class="doc-kpis">
        <div class="doc-kpi"><small>المجموع الفرعي</small><b>${num(inv.subtotal ?? inv.total_amount)} ${esc(org.currency)}</b></div>
        <div class="doc-kpi"><small>المدفوع</small><b class="credit">${num(inv.paid_amount)} ${esc(org.currency)}</b></div>
        <div class="doc-kpi"><small>المتبقي</small><b class="debit">${remaining} ${esc(org.currency)}</b></div>
        <div class="doc-kpi highlight"><small>إجمالي الفاتورة</small><b>${num(inv.total_amount)} ${esc(org.currency)}</b></div>
      </div>
      <div class="doc-words"><b>المبلغ بالحروف:</b> ${esc(amountToArabicWords(inv.total_amount, org.currency))}</div>
      <div class="doc-foot">
        <div>توقيع المسؤول: ____________________</div>
        <div>${esc(org.footer)}</div>
        <div>توقيع المستلم: ____________________</div>
      </div>
    </div>`;
}

export function buildVoucherPrintHTML(app, v, mode = 'a4') {
  const org = getOrgHeader(app);
  const partners = app?.tradeData?.partners || [];
  const partner = partners.find(p => p.id === v.partner_id);
  const vTitle = v.voucher_type === 'receipt' ? 'سند قبض' : v.voucher_type === 'payment' ? 'سند صرف' : 'سند تحويل';

  if (mode === 'thermal') {
    return `
      <div class="thermal-sheet">
        <div class="th-center">
          <h2>${esc(org.name)}</h2>
          <div class="th-sep"></div>
          <b>${vTitle} #${esc(v.voucher_number)}</b>
          <div>${esc(fmtDate(v.voucher_date))}</div>
        </div>
        <div class="th-sep"></div>
        <div class="th-row"><span>الطرف:</span><b>${esc(partner?.name || 'عام')}</b></div>
        <div class="th-row th-total"><span>المبلغ:</span><b>${num(v.amount)} ${esc(org.currency)}</b></div>
        ${v.note ? `<div class="th-row"><span>البيان:</span><span>${esc(v.note)}</span></div>` : ''}
        <div class="th-sep"></div>
        <div class="th-center"><small>${esc(org.footer)}</small></div>
      </div>`;
  }

  return `
    <div class="doc-sheet">
      <div class="doc-head">
        <div class="doc-brand">
          <img src="./icon-header-96.png" alt="MASAR" class="doc-logo">
          <div><h1>${esc(org.name)}</h1><p>${esc(org.sub)}</p></div>
        </div>
        <div class="doc-meta">
          <div class="doc-title-badge">${vTitle}</div>
          <div>رقم السند: <b>${esc(v.voucher_number)}</b></div>
          <div>التاريخ: <b>${esc(fmtDate(v.voucher_date))}</b></div>
        </div>
      </div>
      <div class="doc-party-box">
        <div><small>${v.voucher_type === 'receipt' ? 'استلمنا من' : 'صُرف إلى'}</small><b>${esc(partner?.name || 'حساب عام')}</b></div>
        <div><small>المبلغ</small><b>${num(v.amount)} ${esc(org.currency)}</b></div>
        <div><small>البيان</small><b>${esc(v.note || '—')}</b></div>
      </div>
      <div class="doc-words"><b>فقط وقدره:</b> ${esc(amountToArabicWords(v.amount, org.currency))}</div>
      <div class="doc-foot">
        <div>أمين الصندوق: ____________________</div>
        <div>${esc(org.footer)}</div>
        <div>المستلم: ____________________</div>
      </div>
    </div>`;
}
