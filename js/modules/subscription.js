/* مسار | MASAR — وحدة اشتراكات المنصة (SaaS Subscriptions Lifecycle) */
import * as api from '../api.js';
import { store } from '../store.js';
import * as ui from '../ui.js';

const PROOF_BUCKET = 'masar-payment-proofs';

const STATUS_AR = {
  trialing: 'فترة تجريبية',
  active: 'نشط',
  past_due: 'متأخر السداد',
  grace_period: 'فترة سماح',
  suspended: 'موقوف',
  expired: 'منتهي',
  cancelled: 'ملغي'
};

const INV_STATUS_AR = {
  unpaid: 'غير مدفوعة',
  pending_review: 'قيد المراجعة',
  paid: 'مدفوعة',
  void: 'ملغاة',
  rejected: 'مرفوضة'
};

export async function loadOrgSubscription(app) {
  const orgId = app.orgCtx && app.orgCtx.active_org && app.orgCtx.active_org.id;
  if (!orgId) return null;
  if (!api.isOnline() || !api.sessionValid()) {
    const cached = await store.kvGet('org_subscription_' + orgId, null);
    if (cached) app.orgSub = cached;
    return app.orgSub;
  }
  try {
    const res = await api.rpc('subscription_get_my_status', { p_org_id: orgId });
    if (res) {
      app.orgSub = res;
      await store.kvSet('org_subscription_' + orgId, res);
    }
  } catch (e) {}
  return app.orgSub;
}

export async function openSubscriptionSheet(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) {
    ui.subscriptionSheet(app);
    return;
  }
  if (!app.orgSub && api.isOnline()) {
    await loadOrgSubscription(app);
  }
  const data = app.orgSub;
  if (!data) {
    ui.openSheet({
      title: 'اشتراك المؤسسة',
      body: `<div class="card"><b>تعذر جلب حالة الاشتراك</b><p class="muted">تأكد من الاتصال بالإنترنت وتنفيذ ملفات الترحيل (004 و 010).</p></div>`
    });
    return;
  }

  const sub = data.subscription || {};
  const plan = data.plan || {};
  const usage = data.usage || {};
  const plans = Array.isArray(data.plans) ? data.plans : [];
  const invoices = Array.isArray(data.invoices) ? data.invoices : [];
  const notifs = Array.isArray(data.notifications) ? data.notifications : [];
  const events = Array.isArray(data.events) ? data.events : [];

  const maxU = plan.max_users ? `${usage.users_count || 0} / ${plan.max_users}` : `${usage.users_count || 0} (غير محدود)`;
  const maxB = plan.max_branches ? `${usage.branches_count || 0} / ${plan.max_branches}` : `${usage.branches_count || 0} (غير محدود)`;
  const maxW = plan.max_warehouses ? `${usage.warehouses_count || 0} / ${plan.max_warehouses}` : `${usage.warehouses_count || 0} (غير محدود)`;

  const plansHtml = plans
    .filter(p => p.id !== 'free_trial' && p.id !== 'custom')
    .map(p => {
      const isCur = p.id === plan.id && ['active', 'trialing', 'grace_period'].includes(sub.status);
      return `<div class="card" style="margin-top:8px">
        <div style="display:flex;justify-content:space-between;align-items:center">
          <b>${ui.esc(p.name_ar)}</b>
          <span class="pill">${ui.esc(p.monthly_price)} ${ui.esc(p.currency)}/شهر · ${ui.esc(p.yearly_price)}/سنة</span>
        </div>
        <p class="muted" style="margin:6px 0">المستخدمين: ${p.max_users || 'غير محدود'} · الفروع: ${p.max_branches || 'غير محدود'} · المخازن: ${p.max_warehouses || 'غير محدود'}</p>
        <button type="button" class="btn small" data-sub-upgrade="${ui.esc(p.id)}" data-sub-name="${ui.esc(p.name_ar)}" data-sub-m="${p.monthly_price}" data-sub-y="${p.yearly_price}">
          ${isCur ? 'تجديد الباقة' : 'ترقية إلى هذه الباقة'}
        </button>
      </div>`;
    }).join('');

  const invHtml = invoices.length ? `<div class="card" style="margin-top:10px">
    <b>فواتير الاشتراك</b>
    ${invoices.slice(0, 6).map(i => `<div style="display:flex;justify-content:space-between;align-items:center;padding:8px 0;border-bottom:1px solid var(--line)">
      <div>
        <b>${ui.esc(i.invoice_number)}</b>
        <small class="muted" style="display:block">${ui.esc(i.plan_id)} (${i.billing_cycle === 'yearly' ? 'سنوي' : 'شهري'}) · ${ui.esc(i.total_amount)} ${ui.esc(i.currency)}</small>
      </div>
      <div style="display:flex;gap:6px;align-items:center">
        <span class="pill">${ui.esc(INV_STATUS_AR[i.status] || i.status)}</span>
        ${i.status === 'unpaid' || i.status === 'rejected'
          ? `<button type="button" class="btn small" data-sub-pay="${ui.esc(i.id)}" data-sub-amt="${i.total_amount}" data-sub-no="${ui.esc(i.invoice_number)}">دفع</button>`
          : ''}
      </div>
    </div>`).join('')}
  </div>` : '';

  const notifHtml = notifs.length ? `<div class="card" style="margin-top:10px">
    <b>إشعارات المنصة</b>
    ${notifs.slice(0, 4).map(n => `<div style="padding:6px 0;border-bottom:1px solid var(--line)">
      <b>${ui.esc(n.title)}</b>
      <p class="muted" style="margin:2px 0">${ui.esc(n.body)}</p>
    </div>`).join('')}
  </div>` : '';

  const evHtml = events.length ? `<div class="card" style="margin-top:10px">
    <b>سجل الاشتراك</b>
    ${events.slice(0, 5).map(ev => `<div style="padding:4px 0;font-size:12px;color:var(--muted)">
      ${new Date(ev.created_at).toLocaleDateString('ar-YE')} — ${ui.esc(ev.note || ev.event_type)}
    </div>`).join('')}
  </div>` : '';

  ui.openSheet({
    title: `اشتراك: ${org.name}`,
    body: `<div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center">
          <b>${ui.esc(plan.name_ar || 'تجربة مجانية')}</b>
          <span class="pill">${ui.esc(STATUS_AR[sub.status] || sub.status)}</span>
        </div>
        ${sub.days_left !== null && sub.days_left !== undefined ? `<p class="muted" style="margin:6px 0">المتبقي: <b>${sub.days_left}</b> يوم</p>` : ''}
        <p class="muted">المستخدمون: ${ui.esc(maxU)} · الفروع: ${ui.esc(maxB)} · المخازن: ${ui.esc(maxW)}</p>
      </div>
      ${notifHtml}
      ${invHtml}
      <h3 style="margin:14px 0 4px;font-size:15px">الباقات المتاحة</h3>
      ${plansHtml}
      ${evHtml}
      <div class="mfoot" style="margin-top:12px">
        <button type="button" class="btn light" data-sub-ticket>فتح تذكرة دعم فني</button>
      </div>`
  });
}

export function openUpgradeForm(app, planId, planName, mPrice, yPrice) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return;
  ui.openForm({
    title: `ترقية إلى باقة ${planName}`,
    body: `<label class="field"><span>دورة الفوترة</span><select name="billing_cycle">
        <option value="monthly">شهري (${mPrice} ريال)</option>
        <option value="yearly">سنوي (${yPrice} ريال)</option>
      </select></label>
      <label class="field"><span>كود الخصم / الكوبون (اختياري)</span><input name="coupon_code" placeholder="مثال: MASAR20"></label>`,
    submit: 'إصدار فاتورة الاشتراك',
    onSubmit: async fd => {
      const inv = await api.rpc('subscription_request_upgrade', {
        p_org_id: org.id,
        p_plan_id: planId,
        p_billing_cycle: fd.get('billing_cycle') || 'monthly',
        p_coupon_code: String(fd.get('coupon_code') || '').trim()
      });
      await loadOrgSubscription(app);
      ui.toast(`تم إصدار الفاتورة ${inv.invoice_number} ✓`);
      openPaymentProofForm(app, inv.id, inv.total_amount, inv.invoice_number);
      return false;
    }
  });
}

export function openPaymentProofForm(app, invoiceId, amount, invoiceNo) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return;
  ui.openForm({
    title: `تقديم إثبات دفع — ${invoiceNo}`,
    body: `<p class="muted">أدخل بيانات الحوالة أو التحويل البنكي وأرفق صورة الإيصال ليتم اعتمادها من إدارة مسار.</p>
      <label class="field"><span>طريقة الدفع</span><select name="method">
        <option value="bank_transfer">تحويل بنكي</option>
        <option value="remittance">حوالة مالية</option>
        <option value="deposit">إيداع نقدي</option>
      </select></label>
      <div class="formgrid">
        <label class="field"><span>رقم المرجع / الحوالة *</span><input name="reference_no" required placeholder="مثال: 99887766"></label>
        <label class="field"><span>المبلغ المدفوع *</span><input name="amount" type="number" step="0.01" required value="${ui.esc(amount)}"></label>
      </div>
      <label class="field"><span>صورة إثبات التحويل (اختياري)</span><input id="proofFileInput" type="file" accept="image/*,.pdf"></label>`,
    submit: 'إرسال إثبات الدفع',
    onSubmit: async fd => {
      let storagePath = '';
      const fileInput = document.getElementById('proofFileInput');
      const file = fileInput && fileInput.files && fileInput.files[0];
      if (file) {
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase();
        const path = `${org.id}/${invoiceId}_${Date.now()}.${ext}`;
        storagePath = await api.uploadStorageFile(PROOF_BUCKET, path, file);
      }
      await api.rpc('subscription_submit_payment', {
        p_invoice_id: invoiceId,
        p_method: fd.get('method') || 'bank_transfer',
        p_reference_no: String(fd.get('reference_no') || '').trim(),
        p_amount: Number(fd.get('amount') || amount),
        p_storage_path: storagePath || ''
      });
      await loadOrgSubscription(app);
      ui.toast('تم إرسال إثبات الدفع للمراجعة ✓');
      openSubscriptionSheet(app);
      return false;
    }
  });
}

export function openSupportTicketForm(app) {
  const org = app.orgCtx && app.orgCtx.active_org;
  if (!org) return;
  ui.openForm({
    title: 'تذكرة دعم فني',
    body: `<label class="field"><span>الأولوية</span><select name="priority">
        <option value="normal">عادية</option>
        <option value="high">عالية</option>
        <option value="urgent">عاجلة</option>
      </select></label>
      <label class="field"><span>عنوان المشكلة / الطلب *</span><input name="subject" required placeholder="مثال: استفسار حول الفواتير"></label>
      <label class="field"><span>التفاصيل *</span><textarea name="message" required placeholder="اشرح طلبك بوضوح..."></textarea></label>`,
    submit: 'إرسال التذكرة',
    onSubmit: async fd => {
      await api.rpc('subscription_submit_ticket', {
        p_org_id: org.id,
        p_subject: String(fd.get('subject') || '').trim(),
        p_message: String(fd.get('message') || '').trim(),
        p_priority: fd.get('priority') || 'normal'
      });
      ui.toast('تم إرسال تذكرة الدعم الفني بنجاح ✓');
      openSubscriptionSheet(app);
      return false;
    }
  });
}
