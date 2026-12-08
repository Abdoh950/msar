/* مسار | MASAR — وحدة العمليات التجارية: الأصناف، المبيعات، المشتريات */
import * as api from '../api.js';
import { store } from '../store.js';
import * as ui from '../ui.js';
import { num, fmtDate } from '../core.js';
import { openStatementSheet, buildTradePartnerEntries } from './statement.js';
import { printDocument, buildInvoicePrintHTML } from './print.js';

export async function loadTradeData(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return null;
  if (!api.isOnline() || !api.sessionValid()) {
    const cached = await store.kvGet('trade_data_' + org.id, null);
    if (cached) app.tradeData = cached;
    return app.tradeData;
  }
  try {
    const res = await api.rpc('trade_get_workspace_data', { p_org_id: org.id });
    if (res) {
      app.tradeData = res;
      await store.kvSet('trade_data_' + org.id, res);
    }
  } catch (e) {}
  return app.tradeData;
}

export function openTradeSheet(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return ui.toast('أنشئ مؤسسة أولًا من «المؤسسة والفروع والعملات»');
  const d = app.tradeData || { partners: [], items: [], sales_invoices: [], purchase_invoices: [] };

  ui.openSheet({
    title: 'المبيعات والمشتريات والأصناف',
    body: `<div class="stats" style="margin-bottom:12px">
        <div class="stat"><small>الأصناف</small><strong>${(d.items || []).length}</strong></div>
        <div class="stat"><small>الأطراف</small><strong>${(d.partners || []).length}</strong></div>
        <div class="stat"><small>فواتير البيع</small><strong>${(d.sales_invoices || []).length}</strong></div>
        <div class="stat"><small>فواتير الشراء</small><strong>${(d.purchase_invoices || []).length}</strong></div>
      </div>
      <div class="settings card">
        <button type="button" class="row" data-trade-view="partners"><span class="avatar">👥</span><span class="rowmain"><b>العملاء والموردين (كشوف الحساب)</b><small>إضافة عميل/مورد، كشف حساب تفصيلي، وطباعة PDF</small></span>←</button>
        <button type="button" class="row" data-trade-view="items"><span class="avatar">📦</span><span class="rowmain"><b>الأصناف والخدمات</b><small>الكميات المتوفرة، متوسط التكلفة، والأسعار</small></span>←</button>
        <button type="button" class="row" data-trade-view="sales"><span class="avatar">🧾</span><span class="rowmain"><b>فواتير المبيعات</b><small>فواتير نقدية وآجلة وعروض أسعار وترحيل آلي</small></span>←</button>
        <button type="button" class="row" data-trade-view="purchases"><span class="avatar">🛒</span><span class="rowmain"><b>فواتير المشتريات</b><small>توريد المخزون وتحديث متوسط التكلفة</small></span>←</button>
      </div>`,
    footer: `<button type="button" class="btn light" data-close>إغلاق</button>
      <button type="button" class="btn" data-trade-new-sale>+ فاتورة مبيعات</button>`
  });
}

export function openItemsSheet(app) {
  const items = (app.tradeData && app.tradeData.items) || [];
  const rows = items.map(i => `
    <div class="row">
      <span class="avatar" style="font-size:11px">${ui.esc(i.sku)}</span>
      <span class="rowmain">
        <b>${ui.esc(i.name_ar)}</b>
        <small>بيع: ${num(i.sale_price)} · تكلفة: ${num(i.avg_cost)} · ${i.item_type === 'service' ? 'خدمة' : 'صنف مخزني'}</small>
      </span>
      <span class="balance"><b>${i.item_type === 'service' ? '∞' : num(i.qty_on_hand)}</b><small>المتوفر</small></span>
    </div>`).join('');

  ui.openSheet({
    title: 'الأصناف والخدمات',
    body: `<div class="list">${rows || '<div class="empty">لا توجد أصناف مضافة بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="trade">رجوع</button>
      <button type="button" class="btn" data-trade-new-item>+ صنف جديد</button>`
  });
}

export function openNewItemForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  ui.openForm({
    title: 'إضافة صنف / خدمة',
    body: `<div class="formgrid">
        <label class="field"><span>رمز الصنف (SKU) *</span><input name="sku" required placeholder="ITM-001"></label>
        <label class="field"><span>النوع</span><select name="item_type">
          <option value="product">صنف مخزني</option>
          <option value="service">خدمة</option>
        </select></label>
      </div>
      <label class="field"><span>اسم الصنف *</span><input name="name_ar" required placeholder="مثال: شاحن أصلي"></label>
      <div class="formgrid">
        <label class="field"><span>سعر البيع *</span><input name="sale_price" type="number" step="0.01" required value="0"></label>
        <label class="field"><span>سعر الشراء</span><input name="purchase_price" type="number" step="0.01" value="0"></label>
      </div>
      <label class="field"><input type="checkbox" name="track_serial" value="1" style="width:auto;margin-left:6px"> تتبع الرقم التسلسلي / IMEI</label>`,
    submit: 'حفظ الصنف',
    onSubmit: async fd => {
      await api.authed('/rest/v1/items', {
        method: 'POST',
        body: {
          organization_id: org.id,
          sku: String(fd.get('sku') || '').trim().toUpperCase(),
          name_ar: String(fd.get('name_ar') || '').trim(),
          item_type: fd.get('item_type') || 'product',
          sale_price: num(fd.get('sale_price')),
          purchase_price: num(fd.get('purchase_price')),
          track_serial: fd.get('track_serial') === '1'
        }
      });
      await loadTradeData(app);
      ui.toast('تمت إضافة الصنف ✓');
      openItemsSheet(app);
      return false;
    }
  });
}

export function openSalesSheet(app) {
  const list = (app.tradeData && app.tradeData.sales_invoices) || [];
  const statusMap = { draft: 'مسودة', posted: 'مرحّلة', cancelled: 'ملغاة' };
  const rows = list.map(s => `
    <div class="row">
      <span class="rowmain">
        <b>${ui.esc(s.invoice_number)} · ${ui.esc(statusMap[s.status] || s.status)}</b>
        <small>${fmtDate(s.invoice_date)} · الإجمالي: ${num(s.total_amount)} · المدفوع: ${num(s.paid_amount)}</small>
      </span>
      <div style="display:flex;gap:5px;flex-wrap:wrap">
        ${s.status === 'draft' && s.doc_type !== 'quote' ? `<button type="button" class="btn small" data-trade-post-sale="${ui.esc(s.id)}">اعتماد</button>` : ''}
        <button type="button" class="btn light small" data-trade-print-sale="${ui.esc(s.id)}" data-mode="a4">PDF</button>
        <button type="button" class="btn light small" data-trade-print-sale="${ui.esc(s.id)}" data-mode="thermal">80mm</button>
      </div>
    </div>`).join('');

  ui.openSheet({
    title: 'فواتير المبيعات',
    body: `<div class="list">${rows || '<div class="empty">لا توجد فواتير مبيعات بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="trade">رجوع</button>
      <button type="button" class="btn" data-trade-new-sale>+ فاتورة مبيعات</button>`
  });
}

export function openNewSaleForm(app) {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  const branch = (ctx.branches || [])[0];
  const wh = (ctx.warehouses || [])[0];
  const items = (app.tradeData && app.tradeData.items) || [];
  const partners = ((app.tradeData && app.tradeData.partners) || []).filter(p => p.partner_type !== 'supplier');
  if (!branch || !wh) return ui.toast('تأكد من وجود فرع ومخزن');
  if (!items.length) { ui.toast('أضف صنفًا أولًا'); return openNewItemForm(app); }

  ui.openForm({
    title: 'فاتورة مبيعات جديدة',
    body: `<div class="formgrid">
        <label class="field"><span>العميل</span><select name="partner_id">
          <option value="">عميل نقدي عام</option>
          ${partners.map(p => `<option value="${ui.esc(p.id)}">${ui.esc(p.name)}</option>`).join('')}
        </select></label>
        <label class="field"><span>طريقة الدفع</span><select name="payment_mode">
          <option value="cash">نقدي كامل</option>
          <option value="credit">آجل (على الحساب)</option>
          <option value="partial">سداد جزئي</option>
        </select></label>
      </div>
      <label class="field"><span>الصنف *</span><select name="item_id">
        ${items.map(i => `<option value="${ui.esc(i.id)}">${ui.esc(i.name_ar)} (متوفر: ${num(i.qty_on_hand)} · سعر: ${num(i.sale_price)})</option>`).join('')}
      </select></label>
      <div class="formgrid">
        <label class="field"><span>الكمية *</span><input name="qty" type="number" step="0.001" min="0.001" value="1" required></label>
        <label class="field"><span>سعر الوحدة *</span><input name="unit_price" type="number" step="0.01" min="0" required value="${num(items[0].sale_price)}"></label>
      </div>
      <label class="field"><span>المبلغ المدفوع الآن (للنقدي أو الجزئي)</span><input name="paid_amount" type="number" step="0.01" value="0"></label>`,
    submit: 'حفظ كمسودة',
    onSubmit: async fd => {
      const qty = num(fd.get('qty'));
      const price = num(fd.get('unit_price'));
      const total = num(qty * price);
      const mode = fd.get('payment_mode');
      const paid = mode === 'cash' ? total : mode === 'credit' ? 0 : num(fd.get('paid_amount'));
      const invNum = 'INV-' + Date.now().toString().slice(-6);
      const [inv] = await api.authed('/rest/v1/sales_invoices', {
        method: 'POST',
        prefer: 'return=representation',
        body: {
          organization_id: org.id,
          branch_id: branch.id,
          warehouse_id: wh.id,
          partner_id: fd.get('partner_id') || null,
          invoice_number: invNum,
          doc_type: 'invoice',
          payment_mode: mode,
          subtotal: total,
          total_amount: total,
          paid_amount: paid
        }
      });
      await api.authed('/rest/v1/sales_invoice_lines', {
        method: 'POST',
        body: {
          organization_id: org.id,
          invoice_id: inv.id,
          item_id: fd.get('item_id'),
          qty,
          unit_price: price,
          line_total: total
        }
      });
      await loadTradeData(app);
      ui.toast('تم حفظ الفاتورة كمسودة — اضغط اعتماد لترحيلها ✓');
      openSalesSheet(app);
      return false;
    }
  });
}

export function openPurchasesSheet(app) {
  const list = (app.tradeData && app.tradeData.purchase_invoices) || [];
  const statusMap = { draft: 'مسودة', posted: 'مرحّلة', cancelled: 'ملغاة' };
  const rows = list.map(p => `
    <div class="row">
      <span class="rowmain">
        <b>${ui.esc(p.invoice_number)} · ${ui.esc(statusMap[p.status] || p.status)}</b>
        <small>${fmtDate(p.invoice_date)} · الإجمالي: ${num(p.total_amount)} · المدفوع: ${num(p.paid_amount)}</small>
      </span>
      <div style="display:flex;gap:5px;flex-wrap:wrap">
        ${p.status === 'draft' ? `<button type="button" class="btn small" data-trade-post-pur="${ui.esc(p.id)}">اعتماد</button>` : ''}
        <button type="button" class="btn light small" data-trade-print-pur="${ui.esc(p.id)}" data-mode="a4">PDF</button>
        <button type="button" class="btn light small" data-trade-print-pur="${ui.esc(p.id)}" data-mode="thermal">80mm</button>
      </div>
    </div>`).join('');

  ui.openSheet({
    title: 'فواتير المشتريات',
    body: `<div class="list">${rows || '<div class="empty">لا توجد فواتير مشتريات بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="trade">رجوع</button>
      <button type="button" class="btn" data-trade-new-pur>+ فاتورة مشتريات</button>`
  });
}

export function openNewPurchaseForm(app) {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  const branch = (ctx.branches || [])[0];
  const wh = (ctx.warehouses || [])[0];
  const items = (app.tradeData && app.tradeData.items) || [];
  const suppliers = ((app.tradeData && app.tradeData.partners) || []).filter(p => p.partner_type !== 'customer');
  if (!branch || !wh) return ui.toast('تأكد من وجود فرع ومخزن');
  if (!items.length) { ui.toast('أضف صنفًا أولًا'); return openNewItemForm(app); }
  if (!suppliers.length) return ui.toast('أضف موردًا في النظام أولًا (أو رحّل بياناتك القديمة)');

  ui.openForm({
    title: 'فاتورة مشتريات جديدة',
    body: `<div class="formgrid">
        <label class="field"><span>المورد *</span><select name="partner_id" required>
          ${suppliers.map(p => `<option value="${ui.esc(p.id)}">${ui.esc(p.name)}</option>`).join('')}
        </select></label>
        <label class="field"><span>طريقة الدفع</span><select name="payment_mode">
          <option value="credit">آجل</option>
          <option value="cash">نقدي</option>
          <option value="partial">جزئي</option>
        </select></label>
      </div>
      <label class="field"><span>الصنف *</span><select name="item_id">
        ${items.map(i => `<option value="${ui.esc(i.id)}">${ui.esc(i.name_ar)}</option>`).join('')}
      </select></label>
      <div class="formgrid">
        <label class="field"><span>الكمية *</span><input name="qty" type="number" step="0.001" min="0.001" value="1" required></label>
        <label class="field"><span>تكلفة الوحدة *</span><input name="unit_cost" type="number" step="0.01" min="0" required value="${num(items[0].purchase_price)}"></label>
      </div>
      <label class="field"><span>المبلغ المدفوع الآن</span><input name="paid_amount" type="number" step="0.01" value="0"></label>`,
    submit: 'حفظ كمسودة',
    onSubmit: async fd => {
      const qty = num(fd.get('qty'));
      const cost = num(fd.get('unit_cost'));
      const total = num(qty * cost);
      const mode = fd.get('payment_mode');
      const paid = mode === 'cash' ? total : mode === 'credit' ? 0 : num(fd.get('paid_amount'));
      const invNum = 'PUR-' + Date.now().toString().slice(-6);
      const [inv] = await api.authed('/rest/v1/purchase_invoices', {
        method: 'POST',
        prefer: 'return=representation',
        body: {
          organization_id: org.id,
          branch_id: branch.id,
          warehouse_id: wh.id,
          partner_id: fd.get('partner_id'),
          invoice_number: invNum,
          doc_type: 'invoice',
          payment_mode: mode,
          subtotal: total,
          total_amount: total,
          paid_amount: paid
        }
      });
      await api.authed('/rest/v1/purchase_invoice_lines', {
        method: 'POST',
        body: {
          organization_id: org.id,
          invoice_id: inv.id,
          item_id: fd.get('item_id'),
          qty,
          unit_cost: cost,
          line_total: total
        }
      });
      await loadTradeData(app);
      ui.toast('تم حفظ فاتورة المشتريات كمسودة ✓');
      openPurchasesSheet(app);
      return false;
    }
  });
}

export async function postSale(app, id) {
  await api.rpc('sales_post_invoice', { p_invoice_id: id });
  await loadTradeData(app);
  ui.toast('تم اعتماد فاتورة البيع وخصم المخزون وترحيل القيد ✓');
  openSalesSheet(app);
}

export async function postPurchase(app, id) {
  await api.rpc('purchase_post_invoice', { p_invoice_id: id });
  await loadTradeData(app);
  ui.toast('تم اعتماد فاتورة الشراء وتوريد المخزون وترحيل القيد ✓');
  openPurchasesSheet(app);
}

export function openPartnersSheet(app) {
  const list = (app.tradeData && app.tradeData.partners) || [];
  const typeMap = { customer: 'عميل', supplier: 'مورد', both: 'عميل ومورد' };
  const rows = list.map(p => `
    <div class="row">
      <span class="avatar">${ui.esc((p.name || 'ط')[0])}</span>
      <span class="rowmain">
        <b>${ui.esc(p.name)}</b>
        <small>${ui.esc(typeMap[p.partner_type] || p.partner_type)}${p.phone ? ' · ' + ui.esc(p.phone) : ''}</small>
      </span>
      <button type="button" class="btn small" data-trade-partner-stmt="${ui.esc(p.id)}">كشف حساب</button>
    </div>`).join('');

  ui.openSheet({
    title: 'العملاء والموردين (كشوف الحساب)',
    body: `<div class="list">${rows || '<div class="empty">لا يوجد عملاء أو موردين مسجلين في المؤسسة بعد.</div>'}</div>`,
    footer: `<button type="button" class="btn light" data-act="trade">رجوع</button>
      <button type="button" class="btn" data-trade-new-partner>+ عميل / مورد جديد</button>`
  });
}

export function openNewPartnerForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  ui.openForm({
    title: 'إضافة عميل / مورد للمؤسسة',
    body: `<label class="field"><span>الاسم *</span><input name="name" required placeholder="اسم العميل أو المورد"></label>
      <div class="formgrid">
        <label class="field"><span>التصنيف</span><select name="partner_type">
          <option value="customer">عميل</option>
          <option value="supplier">مورد</option>
          <option value="both">عميل ومورد</option>
        </select></label>
        <label class="field"><span>الهاتف</span><input name="phone" type="tel" placeholder="777000000"></label>
      </div>
      <label class="field"><span>الحد الائتماني</span><input name="credit_limit" type="number" step="0.01" value="0"></label>`,
    submit: 'حفظ الطرف',
    onSubmit: async fd => {
      await api.authed('/rest/v1/partners', {
        method: 'POST',
        body: {
          organization_id: org.id,
          name: String(fd.get('name') || '').trim(),
          partner_type: fd.get('partner_type') || 'customer',
          phone: String(fd.get('phone') || '').trim(),
          credit_limit: num(fd.get('credit_limit'))
        }
      });
      await loadTradeData(app);
      ui.toast('تمت إضافة الطرف بنجاح ✓');
      openPartnersSheet(app);
      return false;
    }
  });
}

export function openPartnerStatement(app, partnerId) {
  const partner = ((app.tradeData && app.tradeData.partners) || []).find(p => p.id === partnerId);
  if (!partner) return ui.toast('الطرف غير موجود');
  const entries = buildTradePartnerEntries(app, partner);
  openStatementSheet(app, {
    party: { id: partner.id, name: partner.name, phone: partner.phone, type: partner.partner_type },
    entries,
    isLocal: false
  });
}

export function printSaleInvoice(app, id, mode = 'a4') {
  const inv = ((app.tradeData && app.tradeData.sales_invoices) || []).find(s => s.id === id);
  if (!inv) return ui.toast('الفاتورة غير موجودة');
  printDocument(buildInvoicePrintHTML(app, inv, 'sale', mode), { mode, title: `فاتورة_${inv.invoice_number}` });
}

export function printPurchaseInvoice(app, id, mode = 'a4') {
  const inv = ((app.tradeData && app.tradeData.purchase_invoices) || []).find(p => p.id === id);
  if (!inv) return ui.toast('الفاتورة غير موجودة');
  printDocument(buildInvoicePrintHTML(app, inv, 'purchase', mode), { mode, title: `مشتريات_${inv.invoice_number}` });
}
