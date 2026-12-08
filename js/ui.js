/* مسار — واجهة المستخدم (عرض فقط) */
import { money, fmtDate, KIND_LABEL, balanceOf, alive, num } from './core.js';
import { openStatementSheet, buildLocalPersonEntries } from './modules/statement.js';

export const $ = s => document.querySelector(s);
export const $$ = s => [...document.querySelectorAll(s)];
const MAP = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
export const esc = v => String(v ?? '').replace(/[&<>"']/g, c => MAP[c]);

export function toast(msg, ms = 2800) {
  const t = $('#toast');
  if (!t) return;
  t.textContent = msg;
  t.classList.add('show');
  clearTimeout(toast._t);
  toast._t = setTimeout(() => t.classList.remove('show'), ms);
}

let submitHandler = null;

export function closeModal() {
  const m = $('#modal');
  if (m && m.open) m.close();
}

function mountModal({ title, body, footer, onSubmit }) {
  $('#modalTitle').textContent = title;
  $('#modalBody').innerHTML = body;
  $('#modalFoot').innerHTML = footer || '';
  submitHandler = onSubmit || null;
  const form = $('#modalForm');
  form.onsubmit = async e => {
    e.preventDefault();
    if (!submitHandler) return;
    const btn = $$('#modalFoot button[type="submit"]')[0];
    if (btn) { btn.disabled = true; }
    try {
      const ok = await submitHandler(new FormData(form));
      if (ok !== false) closeModal();
    } catch (err) {
      toast(err && err.message ? err.message : 'تعذر إتمام العملية');
    } finally {
      if (btn) btn.disabled = false;
    }
  };
  const m = $('#modal');
  if (!m.open) m.showModal();
}

export function openForm({ title, body, submit = 'حفظ', cancel = 'إلغاء', onSubmit }) {
  mountModal({
    title, body,
    footer: `<button type="button" class="btn light" data-close>${cancel}</button>
             <button type="submit" class="btn">${submit}</button>`,
    onSubmit
  });
}

export function openSheet({ title, body, footer }) {
  mountModal({ title, body, footer: footer || `<button type="button" class="btn light" data-close>إغلاق</button>`, onSubmit: null });
}

/* ============ صفوف ============ */
export function personRow(app, p) {
  const b = balanceOf(app.data.transactions, p);
  const state = b > 0 ? 'مستحق لي' : b < 0 ? 'مستحق عليّ' : 'رصيد صفر';
  const cls = b > 0 ? 'red' : b < 0 ? 'greenText' : '';
  const txs = alive(app.data.transactions).filter(t => t.person_id === p.id);
  const totalDebt = txs.filter(t => t.kind === 'debt').reduce((s, t) => s + num(t.amount), 0);
  const totalPay = txs.filter(t => t.kind === 'payment').reduce((s, t) => s + num(t.amount), 0);
  const pct = totalDebt > 0 ? Math.min(100, Math.round((totalPay / totalDebt) * 100)) : 0;
  const progHtml = totalDebt > 0 ? `<div class="progress-track" title="نسبة السداد ${pct}%"><div class="progress-fill" style="width:${pct}%"></div></div>` : '';
  return `<button class="row" data-open-person="${p.id}">
    <span class="avatar">${esc((p.name || 'م')[0])}</span>
    <span class="rowmain"><b>${esc(p.name)}</b>
      <small>${esc(p.phone || 'بدون هاتف')} · ${p.type === 'supplier' ? 'مورد' : 'عميل'}${totalDebt > 0 ? ` · سداد ${pct}%` : ''}</small>${progHtml}</span>
    <span class="balance"><b class="${cls}">${app.hide ? '••••' : money(Math.abs(b))}</b><small>${state}</small></span>
  </button>`;
}

export function txRow(app, t) {
  const owner = app.data.people.find(p => p.id === t.person_id);
  const positive = ['income', 'cash_in'].includes(t.kind) || (t.kind === 'payment' && owner && owner.type !== 'supplier');
  const ico = t.kind === 'payment' ? '↙' : t.kind === 'expense' ? '−' : t.kind === 'cash_out' ? '↑' : '＋';
  return `<div class="row txrow">
    <span class="avatar">${ico}</span>
    <span class="rowmain"><b>${KIND_LABEL[t.kind] || t.kind}${t.person_id ? ' · ' + esc(owner ? owner.name : 'شخص محذوف') : ''}</b>
      <small>${fmtDate(t.date)}${t.note ? ' · ' + esc(t.note) : ''}${t.category ? ' · ' + esc(t.category) : ''}</small></span>
    <span class="balance"><b class="${positive ? 'greenText' : 'red'}">${money(t.amount)}</b>
      <small>${t.due_date && t.kind === 'debt' ? 'استحقاق ' + fmtDate(t.due_date) : 'مسجل'}</small></span>
    <span class="txops">
      <button type="button" class="miniop" data-edit-tx="${t.id}" title="تعديل">✎</button>
      <button type="button" class="miniop dangerop" data-del-tx="${t.id}" title="حذف">×</button>
    </span>
  </div>`;
}

function syncBanner(app) {
  const s = app.syncState();
  const tone = s.status === 'synced' ? 'ok' : s.status === 'error' ? 'bad' : s.status === 'offline' ? 'warn' : '';
  const label = s.status === 'synced' ? (s.lastSync ? 'متزامن · ' + new Date(s.lastSync).toLocaleTimeString('ar-YE', { hour: '2-digit', minute: '2-digit' }) : 'متزامن')
    : s.status === 'offline' ? 'دون اتصال — الحفظ على الجهاز'
    : s.status === 'syncing' ? 'جارٍ المزامنة…'
    : s.status === 'idle' && s.message ? s.message
    : s.status === 'error' ? 'تعذرت المزامنة'
    : s.status === 'anon' ? 'غير مسجل الدخول' : 'جاهز';
  const pending = s.pending ? `<span class="pill">${s.pending} بانتظار الإرسال</span>` : '';
  return `<div class="syncbar ${tone}"><span class="dot"></span><b>${label}</b>${pending}
    <button class="btn light small" id="syncNowBtn">مزامنة الآن</button></div>`;
}

/* ============ الرسم البياني بهوية مسار ============ */
function buildCashflowChart(app) {
  const txs = alive(app.data.transactions);
  const days = [];
  for (let i = 5; i >= 0; i--) {
    const d = new Date();
    d.setDate(d.getDate() - i);
    const iso = d.toISOString().slice(0, 10);
    const label = d.toLocaleDateString('ar-YE', { weekday: 'short' });
    const inflow = txs.filter(t => t.date === iso && ['income', 'cash_in', 'payment'].includes(t.kind)).reduce((s, t) => s + num(t.amount), 0);
    const outflow = txs.filter(t => t.date === iso && ['expense', 'cash_out', 'debt'].includes(t.kind)).reduce((s, t) => s + num(t.amount), 0);
    days.push({ label, inflow, outflow });
  }
  const maxV = Math.max(1, ...days.map(d => Math.max(d.inflow, d.outflow)));
  const bars = days.map((d, idx) => {
    const x = 18 + idx * 52;
    const hIn = Math.round((d.inflow / maxV) * 76);
    const hOut = Math.round((d.outflow / maxV) * 76);
    return `<g>
      <rect x="${x}" y="${86 - hIn}" width="14" height="${Math.max(3, hIn)}" rx="5" fill="#2B124C"/>
      <rect x="${x + 17}" y="${86 - hOut}" width="14" height="${Math.max(3, hOut)}" rx="5" fill="#854F6C"/>
      <text x="${x + 15}" y="102" text-anchor="middle" font-size="9" fill="#522B5B" font-family="Cairo,sans-serif">${esc(d.label)}</text>
    </g>`;
  }).join('');
  return `<div class="chart-card">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px">
      <b style="font-size:13px;color:#190019">حركة التدفقات (آخر 6 أيام)</b>
      <span class="pill">بيانات حقيقية</span>
    </div>
    <svg viewBox="0 0 330 110" width="100%" height="118" aria-label="حركة التدفقات">
      <line x1="10" y1="86" x2="320" y2="86" stroke="#DFB6B2" stroke-width="1"/>
      ${bars}
    </svg>
    <div class="chart-legend">
      <span><i style="background:#2B124C"></i>التحصيل والإيرادات</span>
      <span><i style="background:#854F6C"></i>المصروفات والديون</span>
    </div>
  </div>`;
}

/* ============ الشاشات ============ */
function home(app) {
  const t = app.totals();
  const c = app.cash();
  const overdue = app.overdue();
  const recent = app.sortedTx().slice(0, 4);

  // استخلاص أرصدة الصناديق والبنوك الحقيقية إن وجدت
  const fin = app.orgFin || {};
  const cashAccounts = Array.isArray(fin.cash_accounts) ? fin.cash_accounts : [];
  const hasOrgCash = cashAccounts.length > 0;
  const safesTotal = hasOrgCash
    ? cashAccounts.filter(a => a.kind !== 'bank').reduce((s, a) => s + num(a.balance), 0)
    : Math.max(0, c.net);
  const banksTotal = hasOrgCash
    ? cashAccounts.filter(a => a.kind === 'bank').reduce((s, a) => s + num(a.balance), 0)
    : 0;
  const totalAvailable = safesTotal + banksTotal;

  // مؤشرات المبيعات والمشتريات والأرباح الحقيقية
  const trade = app.orgTrade || {};
  const salesTotal = Array.isArray(trade.sales) ? trade.sales.filter(x => x.status === 'posted').reduce((s, x) => s + num(x.total_amount), 0) : 0;
  const purchasesTotal = Array.isArray(trade.purchases) ? trade.purchases.filter(x => x.status === 'posted').reduce((s, x) => s + num(x.total_amount), 0) : 0;
  const stmts = fin.statements || {};
  const netProfit = stmts.net_profit !== undefined ? num(stmts.net_profit) : (c.income - c.expense);

  const mask = v => app.hide ? '••••' : money(v);

  return `<div class="instbar" id="installBar" hidden><span style="font-size:22px">⤓</span><div><b>ثبّت MASAR على جهازك</b><small>تطبيق محاسبي مستقل بأيقونة</small></div><button class="btn" id="installBarBtn">تثبيت</button></div>
    <div class="hero-plum">
      <div class="herohead">
        <span>إجمالي الأرصدة النقدية المتاحة</span>
        <button id="hideBalances">${app.hide ? 'إظهار 👁' : 'إخفاء 👁'}</button>
      </div>
      <div class="amount-main">${mask(totalAvailable)}</div>
      <div class="sub-balances">
        <div><small>النقدية في الصناديق</small><b>${mask(safesTotal)}</b></div>
        <div><small>أرصدة البنوك</small><b>${mask(banksTotal)}</b></div>
      </div>
    </div>

    <div class="kpi-mini-grid">
      <div class="kpi-mini"><small>المبيعات</small><b>${mask(salesTotal)}</b></div>
      <div class="kpi-mini"><small>المشتريات</small><b>${mask(purchasesTotal)}</b></div>
      <div class="kpi-mini"><small>صافي الربح</small><b class="${netProfit >= 0 ? 'greenText' : 'red'}">${mask(netProfit)}</b></div>
      <div class="kpi-mini"><small>المصروفات</small><b>${mask(c.expense)}</b></div>
      <div class="kpi-mini"><small>مستحق من العملاء</small><b class="greenText">${mask(t.receivable)}</b></div>
      <div class="kpi-mini"><small>مستحق للموردين</small><b class="red">${mask(t.payable)}</b></div>
    </div>

    <div class="section"><h2>العمليات السريعة</h2><span class="muted">إدخال فوري</span></div>
    <div class="qa-grid">
      <button class="qa-btn" data-trade-new-sale><span class="qa-ico">🧾</span><b>إضافة مبيعة</b></button>
      <button class="qa-btn" data-trade-new-pur><span class="qa-ico">📦</span><b>إضافة مشتريات</b></button>
      <button class="qa-btn" data-action="payment"><span class="qa-ico">↙</span><b>سند قبض</b></button>
      <button class="qa-btn" data-action="debt"><span class="qa-ico">↗</span><b>سند صرف / دين</b></button>
      <button class="qa-btn" data-action="expense"><span class="qa-ico">−</span><b>تسجيل مصروف</b></button>
      <button class="qa-btn" data-action="person"><span class="qa-ico">♙</span><b>إضافة عميل</b></button>
    </div>

    ${buildCashflowChart(app)}

    ${overdue > 0 ? `<div class="card" style="border-color:#C62828;background:#fff5f5">
      <div style="display:flex;justify-content:space-between;align-items:center">
        <b class="red">تنبيه: ديون متأخرة السداد</b>
        <b class="red">${mask(overdue)}</b>
      </div>
    </div>` : ''}

    <div class="section"><h2>آخر العمليات المالية</h2><button class="btn light small" data-nav="tx">عرض الكل</button></div>
    <div class="list">${recent.map(t => txRow(app, t)).join('') || '<div class="empty">لا توجد عمليات بعد. اضغط على + لبدء التسجيل.</div>'}</div>`;
}

function people(app) {
  let list = alive(app.data.people);
  const q = app.query.people.toLowerCase().trim();
  if (q) list = list.filter(p => (`${p.name} ${p.phone || ''} ${p.email || ''}`).toLowerCase().includes(q));
  const f = app.pFilter;
  list = list.filter(p => {
    const b = balanceOf(app.data.transactions, p);
    if (f === 'all') return true;
    if (f === 'customer' || f === 'supplier') return p.type === f;
    if (f === 'receivable') return b > 0;
    if (f === 'payable') return b < 0;
    if (f === 'clear') return b === 0;
    return true;
  });
  const chips = [['all', 'الكل'], ['customer', 'العملاء'], ['supplier', 'الموردون'], ['receivable', 'مستحق لي'], ['payable', 'مستحق عليّ'], ['clear', 'رصيد صفر']];
  return `<div class="title"><div><p class="eyebrow">إدارة الحسابات</p><h1>الأشخاص</h1><p>العملاء والموردون والمعارف.</p></div>
      <button class="btn" data-action="person">＋ إضافة</button></div>
    ${syncBanner(app)}
    <div class="search">⌕ <input id="peopleSearch" value="${esc(app.query.people)}" placeholder="ابحث بالاسم أو الهاتف"></div>
    <div class="chips">${chips.map(([k, l]) => `<button class="chip ${app.pFilter === k ? 'active' : ''}" data-pfilter="${k}">${l}</button>`).join('')}</div>
    <div class="list">${list.map(p => personRow(app, p)).join('') || '<div class="empty">لا توجد نتائج مطابقة.</div>'}</div>`;
}

function txView(app) {
  let list = app.sortedTx();
  const q = app.query.tx.toLowerCase().trim();
  if (q) list = list.filter(t => {
    const p = app.data.people.find(x => x.id === t.person_id);
    return (`${p ? p.name : ''} ${t.note || ''} ${t.category || ''} ${t.kind} ${KIND_LABEL[t.kind] || ''}`).toLowerCase().includes(q);
  });
  if (app.tFilter !== 'all') list = list.filter(t => t.kind === app.tFilter);
  const chips = [['all', 'الكل'], ['debt', 'الديون'], ['payment', 'السدادات'], ['expense', 'المصروفات'], ['income', 'الإيرادات'], ['cash_in', 'إيداعات'], ['cash_out', 'مسحوبات']];
  return `<div class="title"><div><p class="eyebrow">السجل المالي</p><h1>المعاملات</h1><p>الديون والسدادات والمصروفات.</p></div></div>
    ${syncBanner(app)}
    <div class="txQuick">
      <button class="btn light small" data-action="debt">＋ دين</button>
      <button class="btn light small" data-action="payment">↙ سداد</button>
      <button class="btn light small" data-action="expense">− مصروف</button>
      <button class="btn light small" data-action="income">＋ إيراد</button>
    </div>
    <div class="search">⌕ <input id="txSearch" value="${esc(app.query.tx)}" placeholder="ابحث في المعاملات"></div>
    <div class="chips">${chips.map(([k, l]) => `<button class="chip ${app.tFilter === k ? 'active' : ''}" data-tfilter="${k}">${l}</button>`).join('')}</div>
    <div class="list">${list.map(t => txRow(app, t)).join('') || '<div class="empty">لا توجد معاملات مسجلة.</div>'}</div>`;
}

function cash(app) {
  const s = app.cash();
  const rows = alive(app.data.transactions).filter(t => ['cash_in', 'cash_out', 'payment', 'income', 'expense'].includes(t.kind))
    .sort((a, b) => String(b.created_at).localeCompare(String(a.created_at)));
  return `<div class="title"><div><p class="eyebrow">الإدارة المالية</p><h1>الصندوق</h1><p>متابعة التدفقات النقدية.</p></div>
      <div class="cashHeadActions"><button class="btn light small" data-action="cash_out">− سحب</button><button class="btn small" data-action="cash_in">＋ إيداع</button></div></div>
    ${syncBanner(app)}
    <div class="stats">
      <div class="stat"><small>الرصيد الافتتاحي</small><strong>${money(s.opening)}</strong></div>
      <div class="stat"><small>صافي الحركة</small><strong>${money(s.net)}</strong></div>
      <div class="stat"><small>إجمالي الإيرادات</small><strong>${money(s.income)}</strong></div>
      <div class="stat"><small>إجمالي المصروفات</small><strong>${money(s.expense)}</strong></div>
    </div>
    <div class="section"><h2>حركات الصندوق</h2></div>
    <div class="list">${rows.map(t => txRow(app, t)).join('') || '<div class="empty">لا توجد حركات صندوق بعد.</div>'}</div>`;
}

function reports(app) {
  const t = app.totals();
  const s = app.cash();
  const peopleList = alive(app.data.people)
    .map(p => ({ p, b: balanceOf(app.data.transactions, p) }))
    .filter(x => x.b !== 0).sort((a, b) => Math.abs(b.b) - Math.abs(a.b)).slice(0, 6);
  return `<div class="title"><div><p class="eyebrow">نظرة مالية</p><h1>التقارير</h1><p>القوائم والتدفقات من القيود المعتمدة.</p></div></div>
    ${syncBanner(app)}
    ${buildCashflowChart(app)}
    <div class="qa-grid" style="grid-template-columns:repeat(2,1fr)">
      <button class="qa-btn" data-act="statements"><span class="qa-ico">📊</span><b>قائمة الدخل والميزانية</b></button>
      <button class="qa-btn" data-acc-view="trial"><span class="qa-ico">⚖</span><b>ميزان المراجعة</b></button>
      <button class="qa-btn" data-act="aging"><span class="qa-ico">⏳</span><b>أعمار الديون</b></button>
      <button class="qa-btn" data-act="finance"><span class="qa-ico">🏦</span><b>حركة الصناديق</b></button>
      <button class="qa-btn" data-trade-view="items"><span class="qa-ico">📦</span><b>تقارير المخزون</b></button>
    </div>
    <div class="stats">
      <div class="stat"><small>مستحق لي</small><strong>${money(t.receivable)}</strong></div>
      <div class="stat"><small>مستحق عليّ</small><strong>${money(t.payable)}</strong></div>
      <div class="stat"><small>متأخر</small><strong>${money(app.overdue())}</strong></div>
      <div class="stat"><small>صافي الصندوق</small><strong>${money(s.net)}</strong></div>
      <div class="stat"><small>عدد الأطراف</small><strong>${alive(app.data.people).length}</strong></div>
      <div class="stat"><small>العمليات</small><strong>${alive(app.data.transactions).length}</strong></div>
    </div>
    <div class="section"><h2>أكبر الأرصدة</h2></div>
    <div class="list">${peopleList.map(({ p, b }) => personRow(app, p)).join('') || '<div class="empty">كل الأرصدة صفر.</div>'}</div>
    <div class="card" style="margin-top:14px"><b>التصدير والنسخ الاحتياطي</b>
      <p class="muted">نسخة JSON تحتوي كل بياناتك، وملف CSV للمعاملات.</p>
      <div class="mfoot"><button class="btn light" data-act="export">تصدير JSON</button><button class="btn light" data-act="csv">تصدير CSV</button></div>
    </div>`;
}

function more(app) {
  const s = app.syncState();
  const orgSub = app.orgSub && app.orgSub.subscription ? app.orgSub : null;
  const sub = app.data.subscription;
  const planName = orgSub && orgSub.plan ? orgSub.plan.name_ar : (sub && sub.plan ? sub.plan.name_ar : 'الباقة المجانية');
  const subStatus = orgSub ? orgSub.subscription.status : (sub && sub.subscription ? sub.subscription.status : 'active');
  const daysLeft = orgSub ? orgSub.subscription.days_left : (sub && sub.subscription ? sub.subscription.days_left : null);
  const subLabel = (subStatus === 'trial' || subStatus === 'trialing') ? `تجربة مجانية (${daysLeft ?? 14} يوم)`
    : subStatus === 'grace_period' ? `فترة سماح (${daysLeft ?? 0} يوم)`
    : subStatus === 'expired' ? 'منتهي — مجاني'
    : subStatus === 'suspended' ? 'موقوف'
    : planName;
  return `<div class="title"><div><p class="eyebrow">تخصيص التطبيق</p><h1>المزيد</h1><p>الإعدادات والنسخ الاحتياطية والمزامنة.</p></div></div>
    ${syncBanner(app)}
    <div class="account"><span class="av">${esc((app.data.profile.name || 'م')[0])}</span>
      <span class="rowmain"><b>${esc(app.data.profile.name || 'مستخدم مسار')}</b><small>${esc(app.email() || 'غير مسجّل')}</small></span></div>
    <div class="settings card">
      <button class="row" data-act="accounting"><span class="avatar">⚖</span><span class="rowmain"><b>المحاسبة العامة</b><small>دليل الحسابات، القيود، الأستاذ، ميزان المراجعة</small></span>←</button>
      <button class="row" data-act="trade"><span class="avatar">🛒</span><span class="rowmain"><b>المبيعات والمشتريات والأصناف</b><small>الفواتير، المخزون، متوسط التكلفة</small></span>←</button>
      <button class="row" data-act="finance"><span class="avatar">🏦</span><span class="rowmain"><b>الصناديق والسندات والجرد</b><small>سندات القبض والصرف، التسوية الجردية</small></span>←</button>
      <button class="row" data-act="statements"><span class="avatar">📊</span><span class="rowmain"><b>القوائم المالية المعتمدة</b><small>قائمة الدخل والميزانية العمومية</small></span>←</button>
      <button class="row" data-act="profile"><span class="avatar">♙</span><span class="rowmain"><b>الملف الشخصي</b><small>الاسم والنشاط ومفتاح واتساب</small></span>←</button>
      <button class="row" data-act="subscription"><span class="avatar">★</span><span class="rowmain"><b>الاشتراك والباقة</b><small>${esc(subLabel)}</small></span>←</button>
      <button class="row" data-act="lang"><span class="avatar">🌐</span><span class="rowmain"><b>الاتجاه / اللغة</b><small>${document.documentElement.dir === 'rtl' ? 'العربية (RTL)' : 'English (LTR)'}</small></span>←</button>
      <button class="row" data-act="sync-panel"><span class="avatar">☁</span><span class="rowmain"><b>حالة المزامنة</b><small>${s.pending} بانتظار الإرسال · ${s.status === 'synced' ? 'متزامن' : s.status === 'offline' ? 'دون اتصال' : s.status}</small></span>←</button>
      <button class="row" data-act="backup"><span class="avatar">⇩</span><span class="rowmain"><b>نسخة احتياطية</b><small>تنزيل كل البيانات كملف JSON</small></span>←</button>
      <button class="row" data-act="restore"><span class="avatar">⇧</span><span class="rowmain"><b>استعادة نسخة</b><small>دمج ملف سابق مع بياناتك</small></span>←</button>
      <button class="row" data-act="whatsapp"><span class="avatar">◉</span><span class="rowmain"><b>واتساب</b><small>مفتاح الدولة لمشاركة الكشوف</small></span>←</button>
      <button class="row" data-act="install" id="installRow" hidden><span class="avatar">⤓</span><span class="rowmain"><b>تثبيت التطبيق</b><small>أضف مسار إلى شاشة جهازك</small></span>←</button>
      <button class="row" data-act="logout"><span class="avatar">⏻</span><span class="rowmain"><b>تسجيل الخروج</b><small>${s.pending ? 'لديك تغييرات غير مزامنة!' : 'الخروج من الحساب الحالي'}</small></span>←</button>
    </div>
    <div class="card" style="text-align:center"><b>مسار MASAR</b>
      <p class="muted">النسخة 1.0 · يعمل دون إنترنت مع مزامنة تلقائية</p>
      <p class="muted">${s.message ? esc(s.message) : '—'}</p></div>`;
}

export function quickAddSheet(app) {
  openSheet({
    title: 'إضافة عملية سريعة',
    body: `<div class="qa-grid" style="grid-template-columns:repeat(2,1fr)">
      <button type="button" class="qa-btn" data-trade-new-sale><span class="qa-ico">🧾</span><b>فاتورة مبيعات</b></button>
      <button type="button" class="qa-btn" data-trade-new-pur><span class="qa-ico">📦</span><b>فاتورة مشتريات</b></button>
      <button type="button" class="qa-btn" data-action="payment"><span class="qa-ico">↙</span><b>سند قبض / سداد</b></button>
      <button type="button" class="qa-btn" data-action="debt"><span class="qa-ico">↗</span><b>تسجيل دين / صرف</b></button>
      <button type="button" class="qa-btn" data-action="expense"><span class="qa-ico">−</span><b>تسجيل مصروف</b></button>
      <button type="button" class="qa-btn" data-action="income"><span class="qa-ico">＋</span><b>تسجيل إيراد</b></button>
      <button type="button" class="qa-btn" data-action="person"><span class="qa-ico">♙</span><b>إضافة عميل / مورد</b></button>
      <button type="button" class="qa-btn" data-acc-new-je><span class="qa-ico">⚖</span><b>قيد يومية</b></button>
    </div>`
  });
}

export function render(app) {
  const view = $('#view');
  if (!view) return;
  const r = app.route;
  view.innerHTML = r === 'people' ? people(app) : r === 'tx' ? txView(app)
    : r === 'cash' ? cash(app) : r === 'reports' ? reports(app)
    : r === 'more' ? more(app) : home(app);
  $$('.nav button[data-nav]').forEach(b => b.classList.toggle('active', b.dataset.nav === r));
  const hOrg = $('#headerOrgName');
  const hSub = $('#headerSubTitle');
  if (hOrg) hOrg.textContent = app.data.profile.business || 'MASAR | مسار';
  if (hSub) hSub.textContent = 'كل حساب له مسار واضح';
  $$('#installBar,#installRow').forEach(el => { if (el) el.hidden = app.standalone(); });
  const dot = $('#profileBtn');
  if (dot) {
    if (app.data.profile.avatar_data || app.data.profile.avatar_url) {
      const src = app.data.profile.avatar_data || app.data.profile.avatar_url;
      dot.innerHTML = `<img alt="الصورة الشخصية" src="${esc(src)}" style="width:100%;height:100%;object-fit:cover;border-radius:13px">`;
    } else dot.textContent = (app.data.profile.name || 'م').trim()[0] || 'م';
  }
}

/* ============ نماذج ============ */
export function personForm(app, existing) {
  openForm({
    title: existing ? 'تعديل الشخص' : 'إضافة شخص',
    body: `<label class="field"><span>الاسم الكامل *</span><input name="name" required maxlength="90" value="${esc(existing ? existing.name : '')}"></label>
      <div class="formgrid">
        <label class="field"><span>رقم الهاتف</span><input name="phone" inputmode="tel" value="${esc(existing ? existing.phone : '')}"></label>
        <label class="field"><span>نوع الحساب</span><select name="type">
          <option value="customer" ${existing && existing.type === 'supplier' ? '' : 'selected'}>عميل / شخص</option>
          <option value="supplier" ${existing && existing.type === 'supplier' ? 'selected' : ''}>مورد</option></select></label>
      </div>
      <label class="field"><span>البريد الإلكتروني (اختياري)</span><input name="email" type="email" value="${esc(existing ? existing.email : '')}"></label>
      <label class="field"><span>العنوان / ملاحظات</span><textarea name="note">${esc(existing ? existing.note : '')}</textarea></label>
      ${existing ? '<div class="mfoot"><button type="button" class="btn danger" data-del-person="' + existing.id + '">حذف الشخص</button></div>' : ''}`,
    submit: existing ? 'حفظ' : 'إضافة',
    onSubmit: fd => app.savePerson(fd, existing)
  });
}

export function txForm(app, kind, personId, existing) {
  const people = alive(app.data.people);
  if (['debt', 'payment'].includes(kind) && !people.length) {
    toast('أضف شخصًا أولًا');
    personForm(app, null);
    return;
  }
  const k = existing ? existing.kind : kind;
  const needsPerson = ['debt', 'payment'].includes(k);
  const opts = people.map(p => `<option value="${p.id}" ${(existing && existing.person_id === p.id) || personId === p.id ? 'selected' : ''}>${esc(p.name)} (${p.type === 'supplier' ? 'مورد' : 'عميل'})</option>`).join('');
  const quotes = `<div class="hint">كل عملية تُحفظ على جهازك فورًا، وتُرسل تلقائيًا عند توفر الإنترنت.</div>`;
  openForm({
    title: existing ? 'تعديل ' + (KIND_LABEL[k] || 'معاملة') : (KIND_LABEL[k] || 'معاملة'),
    body: `${needsPerson ? `<label class="field"><span>الشخص *</span><select name="person_id" required>${opts}</select></label>` : ''}
      <label class="field"><span>المبلغ *</span><input class="amount-hero-input" name="amount" type="number" min="0.01" step="0.01" required inputmode="decimal" value="${existing ? esc(existing.amount) : ''}" placeholder="0.00"></label>
      <label class="field"><span>الوصف / المرجع</span><input name="note" maxlength="180" value="${esc(existing ? existing.note : '')}"></label>
      <div class="formgrid">
        <label class="field"><span>التاريخ *</span><input name="date" type="date" required value="${esc(existing ? String(existing.date).slice(0, 10) : app.today())}"></label>
        <label class="field"><span>${k === 'debt' ? 'تاريخ الاستحقاق' : 'التصنيف'}</span>
          ${k === 'debt' ? `<input name="due_date" type="date" value="${esc(existing && existing.due_date ? String(existing.due_date).slice(0, 10) : '')}">`
      : `<input name="category" maxlength="40" value="${esc(existing ? existing.category : '')}" placeholder="مثال: إيجار / نقل">`}</label>
      </div>${quotes}`,
    submit: 'حفظ المعاملة',
    onSubmit: fd => app.saveTx(fd, k, existing)
  });
}

export function personDetails(app, p) {
  const entries = buildLocalPersonEntries(app, p);
  const rows = alive(app.data.transactions).filter(t => t.person_id === p.id)
    .sort((a, c) => String(c.date).localeCompare(String(a.date)));
  p._waLines = rows.map(t => `${fmtDate(t.date)} — ${KIND_LABEL[t.kind] || t.kind}: ${money(t.amount)}${t.note ? ' (' + t.note + ')' : ''}`).join('\n');
  openStatementSheet(app, {
    party: { id: p.id, name: p.name, phone: p.phone, type: p.type },
    entries,
    isLocal: true,
    rawPerson: p
  });
}

export function profileForm(app) {
  const d = app.data;
  openForm({
    title: 'الملف الشخصي',
    body: `<label class="field"><span>اسم المستخدم *</span><input name="name" required value="${esc(d.profile.name || '')}"></label>
      <label class="field"><span>اسم النشاط</span><input name="business" value="${esc(d.profile.business || '')}"></label>
      <label class="field"><span>طريقة الاستخدام</span><select name="mode">
        <option value="personal" ${d.profile.mode === 'personal' ? 'selected' : ''}>شخصي</option>
        <option value="business" ${d.profile.mode === 'business' ? 'selected' : ''}>نشاط تجاري</option>
        <option value="both" ${d.profile.mode === 'both' ? 'selected' : ''}>شخصي وتجاري</option></select></label>
      <label class="field"><span>مفتاح الدولة لواتساب (بدون +)</span><input name="whatsapp_country" inputmode="numeric" value="${esc(d.settings.whatsapp_country || '967')}"></label>
      <label class="field"><span>الرصيد الافتتاحي للصندوق</span><input name="opening" type="number" step="0.01" value="${esc(d.settings.opening || 0)}"></label>
      <label class="field"><span>صورة الملف الشخصي</span><input id="avatarFile" type="file" accept="image/*"></label>
      <p class="muted">تُحفظ الصورة على الجهاز وتُرفع تلقائيًا عند عودة الإنترنت.</p>`,
    submit: 'حفظ',
    onSubmit: fd => app.saveProfile(fd)
  });
  const af = $('#avatarFile');
  if (af) af.onchange = () => app.pickAvatar(af.files && af.files[0]);
}

export function subscriptionSheet(app) {
  const data = app.data.subscription;
  if (!data) {
    openSheet({
      title: 'الاشتراك والباقة',
      body: `<div class="card"><b>الباقة المجانية</b><p class="muted">جارٍ جلب تفاصيل الاشتراك من الخادم… تأكد من تنفيذ ملف supabase_subscriptions.sql.</p></div>`
    });
    return;
  }
  const sub = data.subscription || {};
  const plan = data.plan || {};
  const usage = data.usage || {};
  const plans = Array.isArray(data.plans) ? data.plans : [];
  const statusMap = { active: 'نشط', trial: 'فترة تجريبية', expired: 'منتهي', canceled: 'ملغي', past_due: 'بانتظار السداد' };
  const maxP = plan.max_people ? `${usage.people_count || 0} / ${plan.max_people}` : `${usage.people_count || 0} (غير محدود)`;
  const maxT = plan.max_tx_per_month ? `${usage.tx_this_month || 0} / ${plan.max_tx_per_month}` : `${usage.tx_this_month || 0} (غير محدود)`;
  const canTrial = !sub.trial_used && (sub.plan_id === 'free' || sub.status === 'expired');

  const plansHtml = plans.map(pl => {
    const isCurrent = pl.id === plan.id && sub.status !== 'expired';
    return `<div class="card" style="margin-top:10px">
      <div style="display:flex;justify-content:space-between;align-items:center">
        <b>${esc(pl.name_ar)}</b>
        <span class="pill">${pl.price > 0 ? esc(pl.price + ' ' + pl.currency) : 'مجاني'}</span>
      </div>
      <p class="muted" style="margin:6px 0">${esc(pl.description_ar || '')}</p>
      ${isCurrent ? '<small class="greenText">✓ باقتك الحالية</small>'
        : pl.price > 0 ? `<button type="button" class="btn small" data-req-plan="${esc(pl.id)}" data-plan-name="${esc(pl.name_ar)}">طلب ترقية</button>` : ''}
    </div>`;
  }).join('');

  openSheet({
    title: 'الاشتراك والباقة',
    body: `<div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center">
          <b>${esc(plan.name_ar || 'الباقة المجانية')}</b>
          <span class="pill">${esc(statusMap[sub.status] || sub.status || 'نشط')}</span>
        </div>
        ${sub.days_left !== null && sub.days_left !== undefined ? `<p class="muted">المتبقي: ${sub.days_left} يوم</p>` : ''}
        <p class="muted">الأشخاص: ${esc(maxP)} · معاملات الشهر: ${esc(maxT)}</p>
      </div>
      ${canTrial ? `<div class="mfoot"><button type="button" class="btn" data-start-trial>تفعيل تجربة برو مجانية (14 يومًا)</button></div>` : ''}
      ${data.pending_request ? `<div class="hint">لديك طلب ترقية قيد المراجعة (${esc(data.pending_request.plan_id)})</div>` : ''}
      ${plansHtml}`
  });
}

export function requestPlanForm(app, planId, planName) {
  openForm({
    title: `ترقية إلى ${planName}`,
    body: `<p class="muted">أدخل رقم مرجع التحويل أو الحوالة ليتم تفعيل باقتك.</p>
      <label class="field"><span>رقم مرجع الدفع / الحوالة *</span><input name="payment_ref" required placeholder="مثال: 12345678"></label>
      <label class="field"><span>ملاحظة (اختياري)</span><textarea name="note" placeholder="اسم المحوّل أو البنك"></textarea></label>`,
    submit: 'إرسال الطلب',
    onSubmit: fd => app.requestPlan(planId, fd.get('payment_ref'), fd.get('note'))
  });
}

export function syncPanel(app) {
  const s = app.syncState();
  openSheet({
    title: 'حالة المزامنة',
    body: `<div class="card"><b>${esc(s.message || '—')}</b>
        <p class="muted">الحالة: ${s.status} · بانتظار الإرسال: ${s.pending}</p>
        <p class="muted">آخر مزامنة: ${s.lastSync ? new Date(s.lastSync).toLocaleString('ar-YE') : 'لم تتم بعد'}</p>
        <p class="muted">مؤشر السحب: ${s.cursor || 0}</p></div>
      <div class="hint">كل تعديل يُحفظ في قاعدة بيانات المتصفح (IndexedDB) داخل طابور صادر، ويُرسل بالترتيب إلى Supabase. عند التعارض يفوز الأحدث زمنيًا، ويُعلَم السجل بالحذف الناعم فلا يعود يظهر على أي جهاز.</div>
      <div class="mfoot"><button type="button" class="btn light" data-act="export">تصدير JSON</button><button type="button" class="btn" data-act="resync">إعادة مزامنة كاملة</button></div>`,
    footer: `<button type="button" class="btn light" data-close>إغلاق</button>
      <button type="button" class="btn danger" data-act="wipe">مسح كل بيانات الحساب</button>`
  });
}

export function authError(msg) {
  const el = $('#authMsg');
  if (!el) return;
  el.textContent = msg || '';
  el.className = 'auth-msg' + (msg && msg.ok ? ' ok' : '');
}
export function authMessage(text, ok) {
  const el = $('#authMsg');
  if (!el) return;
  el.textContent = text || '';
  el.className = 'auth-msg' + (ok ? ' ok' : '');
}
export function setAuthBusy(b, label) {
  const el = $('#authSubmit');
  if (!el) return;
  el.disabled = !!b;
  el.textContent = b ? 'جارٍ…' : label;
}
export { num };
