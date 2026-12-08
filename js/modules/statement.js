/* مسار | MASAR — كشوفات الحسابات التفصيلية وتقرير أعمار الديون */
import { num, fmtDate, todayISO, alive, balanceOf, money } from '../core.js';
import * as ui from '../ui.js';
import { printDocument, exportTableCSV, buildStatementPrintHTML, getOrgHeader } from './print.js';

function esc(s) { return ui.esc(s); }

function computeLedger(entries, { from = '', to = '', query = '' } = {}) {
  const sorted = [...entries].sort((a, b) => String(a.date || '').localeCompare(String(b.date || '')));
  let opening = 0;
  const filtered = [];
  const q = String(query || '').trim().toLowerCase();

  for (const e of sorted) {
    const d = String(e.date || '').slice(0, 10);
    if (from && d < from) {
      opening += num(e.debit) - num(e.credit);
      continue;
    }
    if (to && d > to) continue;
    filtered.push(e);
  }

  let running = num(opening);
  let totalDebit = 0;
  let totalCredit = 0;
  const rows = [];

  for (const e of filtered) {
    const debit = num(e.debit);
    const credit = num(e.credit);
    running = num(running + debit - credit);
    totalDebit = num(totalDebit + debit);
    totalCredit = num(totalCredit + credit);
    if (q) {
      const hay = `${e.ref || ''} ${e.desc || ''} ${e.date || ''}`.toLowerCase();
      if (!hay.includes(q)) continue;
    }
    rows.push({ ...e, running });
  }

  return {
    opening: num(opening),
    totalDebit,
    totalCredit,
    closing: running,
    rows,
    from,
    to
  };
}

export function buildLocalPersonEntries(app, person) {
  const isSupplier = person.type === 'supplier';
  return alive(app.data.transactions)
    .filter(t => t.person_id === person.id && (t.kind === 'debt' || t.kind === 'payment'))
    .map(t => {
      const amt = num(t.amount);
      // العميل: الدين يزيد المستحق لي (مدين)، السداد ينقصه (دائن). المورد: العكس.
      const isDebit = isSupplier ? t.kind === 'payment' : t.kind === 'debt';
      return {
        id: t.id,
        date: String(t.date || t.created_at || '').slice(0, 10),
        ref: t.kind === 'debt' ? 'قيد دين' : 'سند سداد',
        desc: t.note || (t.kind === 'debt' ? 'مبلغ آجل' : 'دفعة مسددة'),
        debit: isDebit ? amt : 0,
        credit: isDebit ? 0 : amt,
        raw: t
      };
    });
}

export function buildTradePartnerEntries(app, partner) {
  const d = app.tradeData || {};
  const fd = app.finData || {};
  const entries = [];

  for (const s of (d.sales_invoices || [])) {
    if (s.partner_id !== partner.id || s.status === 'cancelled') continue;
    entries.push({
      date: String(s.invoice_date || '').slice(0, 10),
      ref: s.invoice_number,
      desc: `فاتورة مبيعات (${s.status === 'posted' ? 'مرحّلة' : 'مسودة'})`,
      debit: num(s.total_amount),
      credit: num(s.paid_amount)
    });
  }
  for (const p of (d.purchase_invoices || [])) {
    if (p.partner_id !== partner.id || p.status === 'cancelled') continue;
    entries.push({
      date: String(p.invoice_date || '').slice(0, 10),
      ref: p.invoice_number,
      desc: `فاتورة مشتريات (${p.status === 'posted' ? 'مرحّلة' : 'مسودة'})`,
      debit: num(p.paid_amount),
      credit: num(p.total_amount)
    });
  }
  for (const v of (fd.vouchers || [])) {
    if (v.partner_id !== partner.id || v.status === 'cancelled') continue;
    entries.push({
      date: String(v.voucher_date || '').slice(0, 10),
      ref: v.voucher_number,
      desc: v.note || (v.voucher_type === 'receipt' ? 'سند قبض' : 'سند صرف'),
      debit: v.voucher_type === 'payment' ? num(v.amount) : 0,
      credit: v.voucher_type === 'receipt' ? num(v.amount) : 0
    });
  }
  return entries;
}

function monthRange(offsetMonths = 0) {
  const now = new Date();
  const y = now.getFullYear();
  const m = now.getMonth() + offsetMonths;
  const start = new Date(y, m, 1);
  const end = new Date(y, m + 1, 0);
  const iso = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  return { from: iso(start), to: iso(end) };
}

export function openStatementSheet(app, { party, entries, isLocal = false, rawPerson = null }) {
  const state = { from: '', to: '', query: '', preset: 'all' };

  const renderContent = () => {
    const st = computeLedger(entries, state);
    st.party = party;

    const typeLabel = party.type === 'supplier' ? 'مورد' : party.type === 'both' ? 'عميل ومورد' : 'عميل';
    st.party.typeLabel = typeLabel;

    const balLabel = st.closing > 0 ? 'مستحق لي (مدين)' : st.closing < 0 ? 'مستحق عليّ (دائن)' : 'رصيد صفر';
    const bodyEl = document.getElementById('modalBody');
    if (!bodyEl) return;

    const rowsHtml = st.rows.map(r => `
      <tr ${r.raw ? `data-edit-tx="${esc(r.raw.id)}" style="cursor:pointer"` : ''}>
        <td>${esc(fmtDate(r.date))}</td>
        <td><b>${esc(r.ref)}</b><br><small class="muted">${esc(r.desc)}</small></td>
        <td class="num ${r.debit ? 'c-red' : ''}">${r.debit ? num(r.debit) : '—'}</td>
        <td class="num ${r.credit ? 'c-green' : ''}">${r.credit ? num(r.credit) : '—'}</td>
        <td class="num bold">${num(r.running)}</td>
      </tr>`).join('');

    bodyEl.innerHTML = `
      <div class="stmt-head-card">
        <div>
          <b>${esc(party.name)}</b>
          <small class="muted">${esc(typeLabel)}${party.phone ? ' · ' + esc(party.phone) : ''}</small>
        </div>
        <div class="stmt-bal">
          <strong style="color:${st.closing > 0 ? 'var(--red)' : st.closing < 0 ? 'var(--green)' : 'var(--p)'}">${money(Math.abs(st.closing))}</strong>
          <small>${balLabel}</small>
        </div>
      </div>

      <div class="stmt-filters">
        <div class="chips" style="margin:0 0 8px">
          <button type="button" class="chip ${state.preset === 'all' ? 'active' : ''}" data-stmt-preset="all">الكل</button>
          <button type="button" class="chip ${state.preset === 'month' ? 'active' : ''}" data-stmt-preset="month">هذا الشهر</button>
          <button type="button" class="chip ${state.preset === 'prev' ? 'active' : ''}" data-stmt-preset="prev">الشهر الماضي</button>
        </div>
        <div class="formgrid">
          <label class="field"><span>من تاريخ</span><input type="date" id="stmtFrom" value="${esc(state.from)}"></label>
          <label class="field"><span>إلى تاريخ</span><input type="date" id="stmtTo" value="${esc(state.to)}"></label>
        </div>
        <div class="search" style="margin-bottom:0">⌕ <input id="stmtSearch" value="${esc(state.query)}" placeholder="بحث في البيان أو المرجع..."></div>
      </div>

      <div class="stats" style="margin:10px 0">
        <div class="stat"><small>الرصيد السابق</small><strong>${num(st.opening)}</strong></div>
        <div class="stat"><small>إجمالي المدين</small><strong class="c-red">${num(st.totalDebit)}</strong></div>
        <div class="stat"><small>إجمالي الدائن</small><strong class="c-green">${num(st.totalCredit)}</strong></div>
        <div class="stat"><small>الرصيد الختامي</small><strong>${num(st.closing)}</strong></div>
      </div>

      <div class="stmt-table-wrap">
        <table class="stmt-table">
          <thead>
            <tr>
              <th>التاريخ</th>
              <th>البيان</th>
              <th>مدين</th>
              <th>دائن</th>
              <th>الرصيد</th>
            </tr>
          </thead>
          <tbody>
            ${st.opening !== 0 ? `
              <tr class="opening-row">
                <td>—</td><td><b>رصيد سابق</b></td>
                <td class="num">${st.opening > 0 ? num(st.opening) : '—'}</td>
                <td class="num">${st.opening < 0 ? num(Math.abs(st.opening)) : '—'}</td>
                <td class="num bold">${num(st.opening)}</td>
              </tr>` : ''}
            ${rowsHtml || '<tr><td colspan="5" class="empty">لا توجد حركات مطابقة.</td></tr>'}
          </tbody>
        </table>
      </div>`;

    bodyEl.querySelectorAll('[data-stmt-preset]').forEach(btn => {
      btn.onclick = () => {
        const p = btn.dataset.stmtPreset;
        state.preset = p;
        if (p === 'all') { state.from = ''; state.to = ''; }
        else if (p === 'month') { Object.assign(state, monthRange(0)); }
        else if (p === 'prev') { Object.assign(state, monthRange(-1)); }
        renderContent();
      };
    });
    const fEl = document.getElementById('stmtFrom');
    const tEl = document.getElementById('stmtTo');
    const qEl = document.getElementById('stmtSearch');
    if (fEl) fEl.onchange = () => { state.from = fEl.value; state.preset = 'custom'; renderContent(); };
    if (tEl) tEl.onchange = () => { state.to = tEl.value; state.preset = 'custom'; renderContent(); };
    if (qEl) qEl.oninput = () => {
      state.query = qEl.value;
      const pos = qEl.selectionStart;
      renderContent();
      const next = document.getElementById('stmtSearch');
      if (next) { next.focus(); try { next.setSelectionRange(pos, pos); } catch (_) {} }
    };

    const printBtn = document.getElementById('stmtPrintBtn');
    if (printBtn) printBtn.onclick = () => {
      printDocument(buildStatementPrintHTML(app, st), {
        mode: 'a4',
        title: `كشف_حساب_${party.name}`
      });
    };
    const csvBtn = document.getElementById('stmtCsvBtn');
    if (csvBtn) csvBtn.onclick = () => {
      exportTableCSV(
        `masar-statement-${party.name}-${todayISO()}.csv`,
        ['التاريخ', 'المرجع', 'البيان', 'مدين', 'دائن', 'الرصيد التراكمي'],
        st.rows.map(r => [r.date, r.ref, r.desc, r.debit, r.credit, r.running])
      );
      ui.toast('تم تصدير كشف الحساب CSV ✓');
    };
    const waBtn = document.getElementById('stmtWaBtn');
    if (waBtn) waBtn.onclick = () => {
      if (isLocal && rawPerson) return app.shareWhatsApp(rawPerson);
      const org = getOrgHeader(app);
      const lines = st.rows.slice(-10).map(r => `${fmtDate(r.date)} | ${r.desc}: مدين ${r.debit} / دائن ${r.credit}`).join('\n');
      const msg = `كشف حساب — ${org.name}\nالطرف: ${party.name}\n${lines ? lines + '\n' : ''}الرصيد الختامي: ${money(Math.abs(st.closing))} (${balLabel})`;
      const phone = String(party.phone || '').replace(/[^\d]/g, '');
      window.open(`https://wa.me/${phone}?text=${encodeURIComponent(msg)}`, '_blank', 'noopener');
    };
  };

  const localBtns = isLocal && rawPerson ? `
    <button type="button" class="btn green small" data-add-tx="debt" data-pid="${esc(rawPerson.id)}">＋ دين</button>
    <button type="button" class="btn small" data-add-tx="payment" data-pid="${esc(rawPerson.id)}">↙ سداد</button>
    <button type="button" class="btn light small" data-edit-person="${esc(rawPerson.id)}">تعديل</button>` : '';

  ui.openSheet({
    title: 'كشف حساب ' + party.name,
    body: '<div class="empty">جارٍ تجهيز الكشف…</div>',
    footer: `<button type="button" class="btn" id="stmtPrintBtn">طباعة / PDF</button>
      <button type="button" class="btn light" id="stmtCsvBtn">تصدير CSV</button>
      <button type="button" class="btn light" id="stmtWaBtn">واتساب</button>
      ${localBtns}
      <button type="button" class="btn light" data-close>إغلاق</button>`
  });
  renderContent();
}

export function openAgingReport(app) {
  const today = new Date(todayISO() + 'T00:00:00');
  const people = alive(app.data.people);
  const txs = alive(app.data.transactions);
  const buckets = { b0_30: 0, b31_60: 0, b61_90: 0, b90p: 0 };
  const rows = [];

  for (const p of people) {
    const bal = balanceOf(txs, p);
    if (bal <= 0) continue;
    const debts = txs.filter(t => t.person_id === p.id && t.kind === 'debt')
      .sort((a, b) => String(a.date).localeCompare(String(b.date)));
    const refDateStr = debts[0] ? String(debts[0].due_date || debts[0].date).slice(0, 10) : todayISO();
    const refDate = new Date(refDateStr + 'T00:00:00');
    const days = Math.max(0, Math.floor((today - refDate) / 86400000));

    if (days <= 30) buckets.b0_30 += bal;
    else if (days <= 60) buckets.b31_60 += bal;
    else if (days <= 90) buckets.b61_90 += bal;
    else buckets.b90p += bal;

    rows.push({ p, bal, days, refDateStr });
  }
  rows.sort((a, b) => b.days - a.days);

  const listHtml = rows.map(r => `
    <div class="row" data-open-person="${esc(r.p.id)}" style="cursor:pointer">
      <span class="avatar">${esc((r.p.name || 'م')[0])}</span>
      <span class="rowmain">
        <b>${esc(r.p.name)}</b>
        <small>أقدم استحقاق: ${fmtDate(r.refDateStr)} · متأخر ${r.days} يوم</small>
      </span>
      <span class="balance"><b class="${r.days > 60 ? 'c-red' : ''}">${money(r.bal)}</b></span>
    </div>`).join('');

  ui.openSheet({
    title: 'تقرير أعمار الديون (Aging Report)',
    body: `<div class="stats" style="margin-bottom:12px">
        <div class="stat"><small>0–30 يوم</small><strong>${money(buckets.b0_30)}</strong></div>
        <div class="stat"><small>31–60 يوم</small><strong>${money(buckets.b31_60)}</strong></div>
        <div class="stat"><small>61–90 يوم</small><strong class="c-red">${money(buckets.b61_90)}</strong></div>
        <div class="stat"><small>+90 يوم</small><strong class="c-red">${money(buckets.b90p)}</strong></div>
      </div>
      <div class="list">${listHtml || '<div class="empty">لا توجد ديون مفتوحة مستحقة.</div>'}</div>`,
    footer: `<button type="button" class="btn" id="agingPrintBtn">طباعة / PDF</button>
      <button type="button" class="btn light" id="agingCsvBtn">تصدير CSV</button>
      <button type="button" class="btn light" data-close>إغلاق</button>`
  });

  const pBtn = document.getElementById('agingPrintBtn');
  if (pBtn) pBtn.onclick = () => {
    const org = getOrgHeader(app);
    const tr = rows.map((r, i) => `<tr><td>${i + 1}</td><td>${esc(r.p.name)}</td><td>${esc(fmtDate(r.refDateStr))}</td><td class="num">${r.days}</td><td class="num bold">${num(r.bal)}</td></tr>`).join('');
    printDocument(`<div class="doc-sheet">
      <div class="doc-head"><div class="doc-brand"><img src="./icon-header-96.png" class="doc-logo"><div><h1>${esc(org.name)}</h1><p>تقرير أعمار الديون</p></div></div><div class="doc-meta"><div class="doc-title-badge">أعمار الديون</div><div>${esc(fmtDate(todayISO()))}</div></div></div>
      <div class="doc-kpis">
        <div class="doc-kpi"><small>0–30 يوم</small><b>${num(buckets.b0_30)}</b></div>
        <div class="doc-kpi"><small>31–60 يوم</small><b>${num(buckets.b31_60)}</b></div>
        <div class="doc-kpi"><small>61–90 يوم</small><b class="debit">${num(buckets.b61_90)}</b></div>
        <div class="doc-kpi highlight"><small>+90 يوم</small><b>${num(buckets.b90p)}</b></div>
      </div>
      <table class="doc-table"><thead><tr><th>#</th><th>الطرف</th><th>أقدم تاريخ</th><th>الأيام</th><th>الرصيد</th></tr></thead><tbody>${tr}</tbody></table>
    </div>`, { mode: 'a4', title: 'تقرير_أعمار_الديون' });
  };
  const cBtn = document.getElementById('agingCsvBtn');
  if (cBtn) cBtn.onclick = () => {
    exportTableCSV(`masar-aging-${todayISO()}.csv`, ['الطرف', 'أقدم تاريخ', 'عدد الأيام', 'الرصيد'], rows.map(r => [r.p.name, r.refDateStr, r.days, r.bal]));
    ui.toast('تم تصدير تقرير أعمار الديون CSV ✓');
  };
}
