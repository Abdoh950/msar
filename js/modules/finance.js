/* مسار | MASAR — وحدة الصناديق والسندات والجرد والقوائم المالية */
import * as api from '../api.js';
import { store } from '../store.js';
import * as ui from '../ui.js';
import { num, fmtDate } from '../core.js';
import { printDocument, buildVoucherPrintHTML } from './print.js';

export async function loadFinanceData(app, from = null, to = null) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return null;
  if (!api.isOnline() || !api.sessionValid()) {
    const cached = await store.kvGet('fin_data_' + org.id, null);
    if (cached) app.finData = cached;
    return app.finData;
  }
  try {
    const res = await api.rpc('acc_get_financial_statements', {
      p_org_id: org.id,
      p_from: from || null,
      p_to: to || null
    });
    if (res) {
      app.finData = res;
      await store.kvSet('fin_data_' + org.id, res);
    }
  } catch (e) {}
  return app.finData;
}

export function openFinanceSheet(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return ui.toast('أنشئ مؤسسة أولًا من «المؤسسة والفروع والعملات»');
  const d = app.finData || { cash_accounts: [], vouchers: [] };
  const cashes = d.cash_accounts || [];
  const vouchers = d.vouchers || [];
  const voucherMap = { receipt: 'سند قبض', payment: 'سند صرف', transfer: 'سند تحويل' };
  const statusMap = { draft: 'مسودة', posted: 'مرحّل', cancelled: 'ملغى' };

  const cashHtml = cashes.map(c => `
    <div class="row">
      <span class="avatar">${c.kind === 'bank' ? '🏦' : '💵'}</span>
      <span class="rowmain"><b>${ui.esc(c.name_ar)}</b><small>${c.kind === 'bank' ? 'حساب بنكي' : 'صندوق نقدي'} · ${ui.esc(c.currency_code)}</small></span>
      <span class="balance"><b>${num(c.balance)}</b><small>الرصيد الدفتري</small></span>
    </div>`).join('');

  const vHtml = vouchers.slice(0, 10).map(v => `
    <div class="row">
      <span class="rowmain"><b>${ui.esc(v.voucher_number)} · ${ui.esc(voucherMap[v.voucher_type] || v.voucher_type)}</b>
        <small>${fmtDate(v.voucher_date)} · ${num(v.amount)} · ${ui.esc(statusMap[v.status] || v.status)}</small></span>
      <div style="display:flex;gap:5px;flex-wrap:wrap">
        ${v.status === 'draft' ? `<button type="button" class="btn small" data-fin-post-v="${ui.esc(v.id)}">ترحيل</button>` : ''}
        <button type="button" class="btn light small" data-fin-print-v="${ui.esc(v.id)}" data-mode="a4">PDF</button>
        <button type="button" class="btn light small" data-fin-print-v="${ui.esc(v.id)}" data-mode="thermal">80mm</button>
      </div>
    </div>`).join('');

  ui.openSheet({
    title: 'الصناديق والسندات والجرد',
    body: `<div class="section" style="margin-top:0"><h2>الصناديق والبنوك</h2></div>
      <div class="list">${cashHtml || '<div class="empty">لا توجد صناديق.</div>'}</div>
      <div class="mfoot">
        <button type="button" class="btn small" data-fin-new-v="receipt">+ سند قبض</button>
        <button type="button" class="btn light small" data-fin-new-v="payment">− سند صرف</button>
        <button type="button" class="btn light small" data-fin-adj>تسوية جرد</button>
      </div>
      <div class="section"><h2>آخر السندات</h2></div>
      <div class="list">${vHtml || '<div class="empty">لا توجد سندات مسجلة بعد.</div>'}</div>`
  });
}

export function openNewVoucherForm(app, type = 'receipt') {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  const branch = (ctx.branches || [])[0];
  const cashes = (app.finData && app.finData.cash_accounts) || [];
  const partners = (app.tradeData && app.tradeData.partners) || [];
  if (!cashes.length) return ui.toast('لا يوجد صندوق رئيسي');

  ui.openForm({
    title: type === 'receipt' ? 'سند قبض جديد' : 'سند صرف جديد',
    body: `<label class="field"><span>الصندوق / البنك *</span><select name="cash_account_id">
        ${cashes.map(c => `<option value="${ui.esc(c.id)}">${ui.esc(c.name_ar)} (${num(c.balance)})</option>`).join('')}
      </select></label>
      <label class="field"><span>الطرف (اختياري — للعميل أو المورد)</span><select name="partner_id">
        <option value="">بدون طرف (إيراد/مصروف عام)</option>
        ${partners.map(p => `<option value="${ui.esc(p.id)}">${ui.esc(p.name)}</option>`).join('')}
      </select></label>
      <div class="formgrid">
        <label class="field"><span>المبلغ *</span><input name="amount" type="number" step="0.01" min="0.01" required></label>
        <label class="field"><span>التاريخ</span><input name="voucher_date" type="date" value="${new Date().toISOString().slice(0, 10)}"></label>
      </div>
      <label class="field"><span>البيان</span><input name="note" placeholder="وصف السند"></label>`,
    submit: 'حفظ كمسودة',
    onSubmit: async fd => {
      const amt = num(fd.get('amount'));
      if (!(amt > 0)) throw new Error('أدخل مبلغًا صحيحًا');
      const vNum = (type === 'receipt' ? 'RV-' : 'PV-') + Date.now().toString().slice(-6);
      await api.authed('/rest/v1/payment_vouchers', {
        method: 'POST',
        body: {
          organization_id: org.id,
          branch_id: branch ? branch.id : null,
          voucher_number: vNum,
          voucher_type: type,
          voucher_date: fd.get('voucher_date'),
          cash_account_id: fd.get('cash_account_id'),
          partner_id: fd.get('partner_id') || null,
          amount: amt,
          amount_base: amt,
          note: String(fd.get('note') || '').trim()
        }
      });
      await loadFinanceData(app);
      ui.toast('تم حفظ السند — اضغط ترحيل لاعتماده ✓');
      openFinanceSheet(app);
      return false;
    }
  });
}

export function openStockAdjustForm(app) {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  const wh = (ctx.warehouses || [])[0];
  const items = (app.tradeData && app.tradeData.items) || [];
  if (!wh || !items.length) return ui.toast('تأكد من وجود مخزن وصنف واحد على الأقل');

  ui.openForm({
    title: 'تسوية جردية للمخزون',
    body: `<label class="field"><span>الصنف *</span><select name="item_id">
        ${items.map(i => `<option value="${ui.esc(i.id)}">${ui.esc(i.name_ar)} (حالي: ${num(i.qty_on_hand)})</option>`).join('')}
      </select></label>
      <label class="field"><span>الكمية المضافة (+) أو المخصومة (−) *</span><input name="qty_delta" type="number" step="0.001" required placeholder="مثال: -2 للتالف أو 5 للزيادة"></label>
      <label class="field"><span>السبب</span><input name="reason" value="تسوية جردية"></label>`,
    submit: 'تنفيذ التسوية',
    onSubmit: async fd => {
      const delta = num(fd.get('qty_delta'));
      if (!delta) throw new Error('أدخل كمية غير صفرية');
      await api.rpc('inventory_post_adjustment', {
        p_org_id: org.id,
        p_warehouse_id: wh.id,
        p_item_id: fd.get('item_id'),
        p_qty_delta: delta,
        p_reason: String(fd.get('reason') || 'تسوية جردية').trim()
      });
      await loadFinanceData(app);
      ui.toast('تمت التسوية الجردية وترحيل القيد ✓');
      openFinanceSheet(app);
      return false;
    }
  });
}

export async function postVoucher(app, id) {
  await api.rpc('cash_post_voucher', { p_voucher_id: id });
  await loadFinanceData(app);
  ui.toast('تم ترحيل السند وإنشاء القيد ✓');
  openFinanceSheet(app);
}

export function printVoucher(app, id, mode = 'a4') {
  const v = ((app.finData && app.finData.vouchers) || []).find(x => x.id === id);
  if (!v) return ui.toast('السند غير موجود');
  printDocument(buildVoucherPrintHTML(app, v, mode), { mode, title: `سند_${v.voucher_number}` });
}

export function openStatementsSheet(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return ui.toast('أنشئ مؤسسة أولًا من «المؤسسة والفروع والعملات»');
  const d = app.finData || {};
  const inc = d.income_statement || {};
  const bs = d.balance_sheet || {};

  ui.openSheet({
    title: 'القوائم المالية المعتمدة',
    body: `<div class="card">
        <b>قائمة الدخل (الأرباح والخسائر)</b>
        <div class="stats" style="margin-top:10px">
          <div class="stat"><small>الإيرادات</small><strong>${num(inc.revenue)}</strong></div>
          <div class="stat"><small>تكلفة المبيعات</small><strong>${num(inc.cogs)}</strong></div>
          <div class="stat"><small>مجمل الربح</small><strong>${num(inc.gross_profit)}</strong></div>
          <div class="stat"><small>المصروفات</small><strong>${num(inc.expense)}</strong></div>
        </div>
        <div class="herofoot" style="border-top-color:var(--border);margin-top:12px;color:var(--text)">
          <span>صافي الربح / الخسارة</span>
          <strong class="${num(inc.net_profit) >= 0 ? 'greenText' : 'red'}">${num(inc.net_profit)}</strong>
        </div>
      </div>
      <div class="card">
        <b>الميزانية العمومية</b>
        <div class="stats" style="margin-top:10px">
          <div class="stat"><small>إجمالي الأصول</small><strong>${num(bs.assets)}</strong></div>
          <div class="stat"><small>الالتزامات</small><strong>${num(bs.liabilities)}</strong></div>
          <div class="stat"><small>حقوق الملكية</small><strong>${num(bs.equity)}</strong></div>
          <div class="stat"><small>الالتزامات + الملكية + الربح</small><strong>${num(bs.liabilities_and_equity)}</strong></div>
        </div>
      </div>`,
    footer: `<button type="button" class="btn light" data-close>إغلاق</button>
      <button type="button" class="btn" onclick="window.print()">طباعة / PDF</button>`
  });
}
