/* مسار | MASAR — وحدة النظام الأساسي: المؤسسة، الفروع، المخازن، العملات، الصلاحيات */
import * as api from '../api.js';
import { store } from '../store.js';
import * as ui from '../ui.js';

export async function loadOrgContext(app, orgId = null) {
  if (!api.isOnline() || !api.sessionValid()) {
    const cached = await store.kvGet('org_context', null);
    if (cached) app.orgCtx = cached;
    return app.orgCtx;
  }
  try {
    const ctx = await api.rpc('org_get_context', orgId ? { p_org_id: orgId } : {});
    if (ctx) {
      app.orgCtx = ctx;
      await store.kvSet('org_context', ctx);
    }
  } catch (e) {}
  return app.orgCtx;
}

export async function createWorkspace(app, fd) {
  const name = String(fd.get('name') || '').trim();
  if (!name) throw new Error('أدخل اسم المؤسسة');
  const ctx = await api.rpc('org_create_workspace', {
    p_name: name,
    p_base_currency: fd.get('base_currency') || 'YER',
    p_tax_number: String(fd.get('tax_number') || '').trim(),
    p_phone: String(fd.get('phone') || '').trim(),
    p_address: String(fd.get('address') || '').trim(),
    p_branch_name: String(fd.get('branch_name') || 'الفرع الرئيسي').trim(),
    p_wh_name: String(fd.get('wh_name') || 'المخزن الرئيسي').trim()
  });
  if (ctx) {
    app.orgCtx = ctx;
    await store.kvSet('org_context', ctx);
  }
  ui.toast('تم إنشاء المؤسسة والفرع ودليل الحسابات بنجاح ✓');
  return ctx;
}

export async function migrateLegacy(app) {
  if (!api.isOnline()) return ui.toast('الترحيل يتطلب اتصالًا بالإنترنت');
  const res = await api.rpc('masar_migrate_legacy_user', {});
  await loadOrgContext(app, res && res.organization_id);
  ui.toast(`تم ترحيل ${res.partners_migrated || 0} طرفًا وإنشاء القيد الافتتاحي ✓`);
  openOrgSheet(app);
}

export function openOnboardingForm(app) {
  ui.openForm({
    title: 'إعداد مؤسسة جديدة',
    body: `<p class="muted">أنشئ مساحة عمل محاسبية مستقلة مع فرع ومخزن ودليل حسابات افتراضي.</p>
      <label class="field"><span>اسم المؤسسة / النشاط *</span><input name="name" required placeholder="مثال: شركة مسار للتجارة"></label>
      <div class="formgrid">
        <label class="field"><span>العملة الأساسية</span><select name="base_currency">
          <option value="YER">ريال يمني (YER)</option>
          <option value="SAR">ريال سعودي (SAR)</option>
          <option value="USD">دولار أمريكي (USD)</option>
        </select></label>
        <label class="field"><span>الرقم الضريبي (اختياري)</span><input name="tax_number" placeholder="123456789"></label>
      </div>
      <div class="formgrid">
        <label class="field"><span>اسم الفرع الرئيسي</span><input name="branch_name" value="الفرع الرئيسي"></label>
        <label class="field"><span>اسم المخزن الرئيسي</span><input name="wh_name" value="المخزن الرئيسي"></label>
      </div>
      <label class="field"><span>الهاتف</span><input name="phone" inputmode="tel"></label>
      <label class="field"><span>العنوان</span><input name="address"></label>`,
    submit: 'إنشاء المؤسسة',
    onSubmit: async fd => {
      await createWorkspace(app, fd);
      ui.render(app);
      return true;
    }
  });
}

export function openAddBranchForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return openOnboardingForm(app);
  ui.openForm({
    title: 'إضافة فرع جديد',
    body: `<div class="formgrid">
        <label class="field"><span>رمز الفرع *</span><input name="code" required placeholder="BR-02"></label>
        <label class="field"><span>اسم الفرع *</span><input name="name" required placeholder="فرع صنعاء"></label>
      </div>
      <label class="field"><span>الهاتف</span><input name="phone" inputmode="tel"></label>
      <label class="field"><span>العنوان</span><input name="address"></label>`,
    submit: 'حفظ الفرع',
    onSubmit: async fd => {
      await api.authed('/rest/v1/branches', {
        method: 'POST',
        body: {
          organization_id: org.id,
          code: String(fd.get('code') || '').trim().toUpperCase(),
          name: String(fd.get('name') || '').trim(),
          phone: String(fd.get('phone') || '').trim(),
          address: String(fd.get('address') || '').trim()
        }
      });
      await loadOrgContext(app, org.id);
      ui.toast('تمت إضافة الفرع ✓');
      openOrgSheet(app);
      return false;
    }
  });
}

export function openAddWarehouseForm(app) {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  const branches = ctx.branches || [];
  if (!org || !branches.length) return openOnboardingForm(app);
  ui.openForm({
    title: 'إضافة مخزن جديد',
    body: `<label class="field"><span>الفرع التابع له *</span><select name="branch_id">
        ${branches.map(b => `<option value="${ui.esc(b.id)}">${ui.esc(b.name)}</option>`).join('')}
      </select></label>
      <div class="formgrid">
        <label class="field"><span>رمز المخزن *</span><input name="code" required placeholder="WH-02"></label>
        <label class="field"><span>اسم المخزن *</span><input name="name" required placeholder="المخزن الفرعي"></label>
      </div>`,
    submit: 'حفظ المخزن',
    onSubmit: async fd => {
      await api.authed('/rest/v1/warehouses', {
        method: 'POST',
        body: {
          organization_id: org.id,
          branch_id: fd.get('branch_id'),
          code: String(fd.get('code') || '').trim().toUpperCase(),
          name: String(fd.get('name') || '').trim()
        }
      });
      await loadOrgContext(app, org.id);
      ui.toast('تمت إضافة المخزن ✓');
      openOrgSheet(app);
      return false;
    }
  });
}

export function openAddRateForm(app) {
  const ctx = app.orgCtx || {};
  const org = ctx.active_org;
  if (!org) return openOnboardingForm(app);
  const curs = ctx.currencies || [];
  ui.openForm({
    title: 'إضافة سعر صرف',
    body: `<div class="formgrid">
        <label class="field"><span>من عملة</span><select name="from_currency">
          ${curs.map(c => `<option value="${ui.esc(c.code)}">${ui.esc(c.code)} - ${ui.esc(c.name_ar)}</option>`).join('')}
        </select></label>
        <label class="field"><span>إلى العملة الأساسية (${ui.esc(org.base_currency)})</span><input value="${ui.esc(org.base_currency)}" disabled></label>
      </div>
      <div class="formgrid">
        <label class="field"><span>سعر الصرف *</span><input name="rate" type="number" step="0.0001" required placeholder="مثال: 530"></label>
        <label class="field"><span>تاريخ السريان</span><input name="effective_date" type="date" value="${new Date().toISOString().slice(0, 10)}"></label>
      </div>`,
    submit: 'حفظ السعر',
    onSubmit: async fd => {
      await api.authed('/rest/v1/exchange_rates', {
        method: 'POST',
        body: {
          organization_id: org.id,
          from_currency: fd.get('from_currency'),
          to_currency: org.base_currency,
          rate: Number(fd.get('rate')),
          effective_date: fd.get('effective_date')
        }
      });
      await loadOrgContext(app, org.id);
      ui.toast('تم حفظ سعر الصرف ✓');
      openOrgSheet(app);
      return false;
    }
  });
}

export function openOrgSheet(app) {
  const ctx = app.orgCtx;
  if (!ctx || !ctx.active_org) {
    ui.openSheet({
      title: 'إعداد المؤسسة (SaaS)',
      body: `<div class="card"><b>لم يتم إعداد مؤسسة محاسبية بعد</b>
          <p class="muted">أنشئ مؤسستك الأولى أو رحّل بياناتك القديمة إلى هيكل المؤسسات والدليل المحاسبي المزدوج.</p></div>
        <div class="mfoot">
          <button type="button" class="btn light" data-org-migrate>ترحيل البيانات القديمة</button>
          <button type="button" class="btn" data-org-new>إنشاء مؤسسة جديدة</button>
        </div>`
    });
    return;
  }

  const org = ctx.active_org;
  const branches = ctx.branches || [];
  const warehouses = ctx.warehouses || [];
  const currencies = ctx.currencies || [];
  const rates = ctx.exchange_rates || [];
  const members = ctx.members || [];

  ui.openSheet({
    title: 'المؤسسة والفروع والعملات',
    body: `<div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center">
          <b>${ui.esc(org.name)}</b>
          <span class="pill">${ui.esc(org.base_currency)}</span>
        </div>
        <p class="muted">${org.tax_number ? 'الرقم الضريبي: ' + ui.esc(org.tax_number) + ' · ' : ''}${ui.esc(org.phone || 'بدون هاتف')}</p>
      </div>
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center"><b>الفروع (${branches.length})</b><button type="button" class="btn light small" data-org-add-branch>+ فرع</button></div>
        <p class="muted">${branches.map(b => ui.esc(b.name)).join(' · ') || '—'}</p>
      </div>
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center"><b>المخازن (${warehouses.length})</b><button type="button" class="btn light small" data-org-add-wh>+ مخزن</button></div>
        <p class="muted">${warehouses.map(w => ui.esc(w.name)).join(' · ') || '—'}</p>
      </div>
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center"><b>العملات وأسعار الصرف (${currencies.length})</b><button type="button" class="btn light small" data-org-add-rate>+ سعر صرف</button></div>
        <p class="muted">${rates.slice(0, 3).map(r => `${r.from_currency} → ${r.to_currency}: ${r.rate}`).join(' | ') || 'العملة الأساسية فقط'}</p>
      </div>
      <div class="card">
        <b>الأعضاء (${members.length})</b>
        <p class="muted">${members.map(m => ui.esc(m.display_name || 'عضو') + (m.is_owner ? ' (مالك)' : '')).join(' · ')}</p>
      </div>`,
    footer: `<button type="button" class="btn light" data-close>إغلاق</button>
      <button type="button" class="btn" data-org-new>+ مؤسسة جديدة</button>`
  });
}
