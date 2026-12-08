/* مسار | MASAR — وحدة المحاسبة العامة: دليل الحسابات، القيود، الأستاذ العام، ميزان المراجعة */
import * as api from '../api.js';
import { store } from '../store.js';
import * as ui from '../ui.js';
import { num, fmtDate } from '../core.js';

export async function loadAccountingData(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return null;
  if (!api.isOnline() || !api.sessionValid()) {
    const cached = await store.kvGet('acc_data_' + org.id, null);
    if (cached) app.accData = cached;
    return app.accData;
  }
  try {
    const res = await api.rpc('acc_get_workspace_data', { p_org_id: org.id });
    if (res) {
      app.accData = res;
      await store.kvSet('acc_data_' + org.id, res);
    }
  } catch (e) {}
  return app.accData;
}

export function openAccountingSheet(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) {
    ui.toast('أنشئ مؤسسة أولًا من «المؤسسة والفروع والعملات»');
    return;
  }
  const data = app.accData || { accounts: [], journals: [] };
  const accounts = data.accounts || [];
  const journals = data.journals || [];

  ui.openSheet({
    title: 'المحاسبة العامة',
    body: `<div class="card">
        <b>${ui.esc(org.name)} — النظام المحاسبي المزدوج</b>
        <p class="muted">الحسابات: ${accounts.length} · القيود المسجلة: ${journals.length}</p>
      </div>
      <div class="settings card">
        <button type="button" class="row" data-acc-view="coa"><span class="avatar">🌳</span><span class="rowmain"><b>دليل الحسابات</b><small>شجرة الأصول والالتزامات والإيرادات والمصروفات</small></span>←</button>
        <button type="button" class="row" data-acc-view="journals"><span class="avatar">📒</span><span class="rowmain"><b>القيود اليومية</b><small>إنشاء مسودة، اعتماد/ترحيل، أو قيد عكسي</small></span>←</button>
        <button type="button" class="row" data-acc-view="trial"><span class="avatar">⚖</span><span class="rowmain"><b>ميزان المراجعة</b><small>أرصدة الحسابات المرحلة ومطابقة المدين والدائن</small></span>←</button>
      </div>`,
    footer: `<button type="button" class="btn light" data-close>إغلاق</button>
      <button type="button" class="btn" data-acc-new-je>+ قيد يومي</button>`
  });
}

export function openCoaSheet(app) {
  const accounts = (app.accData && app.accData.accounts) || [];
  const typeLabel = { asset: 'أصول', liability: 'التزامات', equity: 'ملكية', revenue: 'إيرادات', cogs: 'تكلفة مبيعات', expense: 'مصروفات' };
  const rows = accounts.map(a => `
    <div class="row" style="padding-right:${a.is_group ? 12 : 26}px">
      <span class="avatar" style="font-size:11px">${ui.esc(a.code)}</span>
      <span class="rowmain">
        <b>${ui.esc(a.name_ar)} ${a.is_group ? '(تجميعي)' : ''}</b>
        <small>${ui.esc(typeLabel[a.account_type] || a.account_type)} · ${a.active ? 'نشط' : 'موقوف'}</small>
      </span>
      ${!a.is_group ? `<button type="button" class="btn light small" data-acc-ledger="${ui.esc(a.id)}" data-acc-name="${ui.esc(a.name_ar)}">كشف</button>` : ''}
    </div>`).join('');

  ui.openSheet({
    title: 'دليل الحسابات',
    body: `<div class="list">${rows || '<div class="empty">لا توجد حسابات بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="accounting">رجوع</button>
      <button type="button" class="btn" data-acc-new-acct>+ إضافة حساب</button>`
  });
}

export function openNewAccountForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  const groups = ((app.accData && app.accData.accounts) || []).filter(a => a.is_group);
  ui.openForm({
    title: 'إضافة حساب فرعي',
    body: `<label class="field"><span>الحساب الأب (التجميعي) *</span><select name="parent_id">
        ${groups.map(g => `<option value="${ui.esc(g.id)}" data-type="${ui.esc(g.account_type)}">${ui.esc(g.code)} - ${ui.esc(g.name_ar)}</option>`).join('')}
      </select></label>
      <div class="formgrid">
        <label class="field"><span>رقم الحساب *</span><input name="code" required placeholder="1105"></label>
        <label class="field"><span>نوع الحساب</span><select name="account_type">
          <option value="asset">أصل (مدين)</option>
          <option value="liability">التزام (دائن)</option>
          <option value="equity">حقوق ملكية (دائن)</option>
          <option value="revenue">إيراد (دائن)</option>
          <option value="cogs">تكلفة مبيعات (مدين)</option>
          <option value="expense">مصروف (مدين)</option>
        </select></label>
      </div>
      <label class="field"><span>اسم الحساب بالعربية *</span><input name="name_ar" required placeholder="مثال: بنك الكريمي"></label>`,
    submit: 'حفظ الحساب',
    onSubmit: async fd => {
      const t = fd.get('account_type');
      const normal = ['asset', 'cogs', 'expense'].includes(t) ? 'debit' : 'credit';
      await api.authed('/rest/v1/accounts', {
        method: 'POST',
        body: {
          organization_id: org.id,
          parent_id: fd.get('parent_id') || null,
          code: String(fd.get('code') || '').trim(),
          name_ar: String(fd.get('name_ar') || '').trim(),
          account_type: t,
          normal_balance: normal,
          is_group: false
        }
      });
      await loadAccountingData(app);
      ui.toast('تمت إضافة الحساب ✓');
      openCoaSheet(app);
      return false;
    }
  });
}

export function openJournalsSheet(app) {
  const journals = (app.accData && app.accData.journals) || [];
  const statusMap = { draft: 'مسودة', posted: 'مرحّل', reversed: 'معكوس' };
  const rows = journals.map(j => `
    <div class="row">
      <span class="rowmain">
        <b>${ui.esc(j.entry_number)} · ${ui.esc(statusMap[j.status] || j.status)}</b>
        <small>${fmtDate(j.entry_date)} · ${ui.esc(j.memo || 'بدون بيان')} · مدين ${num(j.total_debit)}</small>
      </span>
      <span class="txops">
        ${j.status === 'draft' ? `<button type="button" class="btn small" data-acc-post="${ui.esc(j.id)}">ترحيل</button>` : ''}
        ${j.status === 'posted' ? `<button type="button" class="btn danger small" data-acc-rev="${ui.esc(j.id)}">عكس</button>` : ''}
      </span>
    </div>`).join('');

  ui.openSheet({
    title: 'القيود اليومية',
    body: `<div class="list">${rows || '<div class="empty">لا توجد قيود يومية بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="accounting">رجوع</button>
      <button type="button" class="btn" data-acc-new-je>+ قيد يومي جديد</button>`
  });
}

export function openNewJournalForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  const accounts = ((app.accData && app.accData.accounts) || []).filter(a => !a.is_group && a.active);
  if (accounts.length < 2) return ui.toast('يجب وجود حسابين فرعيين على الأقل');
  const opts = accounts.map(a => `<option value="${ui.esc(a.id)}">${ui.esc(a.code)} - ${ui.esc(a.name_ar)}</option>`).join('');

  ui.openForm({
    title: 'إنشاء قيد يومي (مسودة)',
    body: `<div class="formgrid">
        <label class="field"><span>التاريخ *</span><input name="entry_date" type="date" required value="${new Date().toISOString().slice(0, 10)}"></label>
        <label class="field"><span>نوع القيد</span><select name="entry_type">
          <option value="manual">قيد يومي يدوي</option>
          <option value="opening">قيد افتتاحي</option>
          <option value="adjustment">قيد تسوية</option>
        </select></label>
      </div>
      <label class="field"><span>البيان *</span><input name="memo" required placeholder="شرح القيد المحاسبي"></label>
      <div class="card">
        <b>الطرف المدين</b>
        <label class="field"><span>الحساب المدين</span><select name="debit_account">${opts}</select></label>
        <label class="field"><span>المبلغ *</span><input name="amount" type="number" step="0.01" min="0.01" required placeholder="0.00"></label>
      </div>
      <div class="card">
        <b>الطرف الدائن</b>
        <label class="field"><span>الحساب الدائن</span><select name="credit_account">${opts}</select></label>
      </div>
      <label class="field"><input type="checkbox" name="auto_post" value="1" style="width:auto;margin-left:6px"> ترحيل القيد فورًا بعد الحفظ</label>`,
    submit: 'حفظ القيد',
    onSubmit: async fd => {
      const amount = num(fd.get('amount'));
      if (!(amount > 0)) throw new Error('أدخل مبلغًا صحيحًا');
      const dAcc = fd.get('debit_account');
      const cAcc = fd.get('credit_account');
      if (dAcc === cAcc) throw new Error('اختر حسابين مختلفين للمدين والدائن');
      const jeId = await api.rpc('acc_create_journal_draft', {
        p_org_id: org.id,
        p_entry_date: fd.get('entry_date'),
        p_memo: String(fd.get('memo') || '').trim(),
        p_entry_type: fd.get('entry_type') || 'manual',
        p_lines: [
          { account_id: dAcc, debit_base: amount, credit_base: 0, description: String(fd.get('memo') || '').trim() },
          { account_id: cAcc, debit_base: 0, credit_base: amount, description: String(fd.get('memo') || '').trim() }
        ]
      });
      if (fd.get('auto_post') === '1' && jeId) {
        await api.rpc('acc_post_journal', { p_journal_id: jeId });
        ui.toast('تم حفظ وترحيل القيد المتوازن ✓');
      } else {
        ui.toast('تم حفظ القيد كمسودة ✓');
      }
      await loadAccountingData(app);
      openJournalsSheet(app);
      return false;
    }
  });
}

export async function postJournal(app, id) {
  await api.rpc('acc_post_journal', { p_journal_id: id });
  await loadAccountingData(app);
  ui.toast('تم اعتماد وترحيل القيد ✓');
  openJournalsSheet(app);
}

export async function reverseJournal(app, id) {
  if (!confirm('إنشاء قيد عكسي لهذا القيد المرحّل؟')) return;
  await api.rpc('acc_reverse_journal', { p_journal_id: id });
  await loadAccountingData(app);
  ui.toast('تم إنشاء القيد العكسي ✓');
  openJournalsSheet(app);
}

export async function openTrialBalance(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return;
  const rows = await api.rpc('acc_get_trial_balance', { p_org_id: org.id });
  let sumD = 0, sumC = 0;
  const html = (rows || []).filter(r => num(r.total_debit) > 0 || num(r.total_credit) > 0).map(r => {
    sumD += num(r.total_debit);
    sumC += num(r.total_credit);
    return `<div class="row">
      <span class="rowmain"><b>${ui.esc(r.code)} · ${ui.esc(r.name_ar)}</b><small>مدين: ${num(r.total_debit)} | دائن: ${num(r.total_credit)}</small></span>
      <span class="balance"><b>${num(r.balance)}</b><small>الرصيد</small></span>
    </div>`;
  }).join('');

  ui.openSheet({
    title: 'ميزان المراجعة',
    body: `<div class="stats" style="margin-bottom:12px">
        <div class="stat"><small>إجمالي المدين</small><strong>${num(sumD)}</strong></div>
        <div class="stat"><small>إجمالي الدائن</small><strong>${num(sumC)}</strong></div>
      </div>
      <div class="list">${html || '<div class="empty">لا توجد حركات مرحلة بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="accounting">رجوع</button>`
  });
}

export async function openAccountLedger(app, accountId, accountName) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return;
  const rows = await api.rpc('acc_get_account_ledger', { p_org_id: org.id, p_account_id: accountId });
  const html = (rows || []).map(r => `
    <div class="row">
      <span class="rowmain"><b>${ui.esc(r.entry_number)} · ${fmtDate(r.entry_date)}</b><small>${ui.esc(r.description || r.memo || '—')}</small></span>
      <span class="balance"><b>${num(r.running_bal)}</b><small>مدين ${num(r.debit_base)} / دائن ${num(r.credit_base)}</small></span>
    </div>`).join('');

  ui.openSheet({
    title: `دفتر الأستاذ: ${accountName}`,
    body: `<div class="list">${html || '<div class="empty">لا توجد حركات مرحلة على هذا الحساب.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-acc-view="coa">رجوع للدليل</button>`
  });
}
