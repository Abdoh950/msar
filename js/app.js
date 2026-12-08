/* مسار — تهيئة التطبيق وربط الواجهة بالمخزن المحلي ومحرّك المزامنة */
import { store } from './store.js';
import * as api from './api.js';
import * as core from './core.js';
import { createSyncEngine } from './sync.js';
import * as ui from './ui.js';
import * as orgMod from './modules/org.js';
import * as accMod from './modules/accounting.js';
import * as tradeMod from './modules/trade.js';
import * as finMod from './modules/finance.js';
import * as subMod from './modules/subscription.js';
import * as stmtMod from './modules/statement.js';

const DEFAULT_PROFILE = { name: 'مستخدم مسار', business: '', mode: 'business', avatar_url: '', avatar_data: '' };
const DEFAULT_SETTINGS = { whatsapp_country: '967', opening: 0 };

const app = {
  data: { profile: { ...DEFAULT_PROFILE }, settings: { ...DEFAULT_SETTINGS }, people: [], transactions: [], subscription: null },
  route: 'home', pFilter: 'all', tFilter: 'all', hide: false,
  query: { people: '', tx: '' },
  today: () => core.todayISO(),
  email: () => api.userEmail(),
  standalone: () => (window.matchMedia && matchMedia('(display-mode: standalone)').matches) || navigator.standalone === true,
  sortedTx() {
    return core.alive(this.data.transactions).sort((a, b) => {
      const ad = String(a.date || ''), bd = String(b.date || '');
      if (ad !== bd) return bd.localeCompare(ad);
      return String(b.created_at || '').localeCompare(String(a.created_at || ''));
    });
  },
  totals() { return core.totals(this.data.people, this.data.transactions); },
  overdue() { return core.overdue(this.data.people, this.data.transactions); },
  cash() { return core.cashSummary(this.data.people, this.data.transactions, this.data.settings.opening); },
  syncState() { return engine ? { ...engine.state } : { status: 'idle', pending: 0, message: '' }; }
};

let engine = null;
let deferredInstall = null;
let authMode = 'login';
let booted = false;

function rerender() { ui.render(app); }

/* ---------------- تحويل الصفوف ---------------- */
function personFromRemote(r) {
  return {
    id: r.id, user_id: r.user_id, name: r.name || '', phone: r.phone || '',
    type: r.type || 'customer', email: r.email || '', note: r.note || '',
    archived: !!r.archived, deleted: !!r.deleted,
    created_at: r.created_at || new Date().toISOString(),
    updated_at: r.updated_at || new Date().toISOString(),
    row_version: Number(r.row_version || 1), sync_seq: r.sync_seq ?? null, dirty: false
  };
}
function txFromRemote(r) {
  return {
    id: r.id, user_id: r.user_id, kind: r.kind, amount: core.num(r.amount),
    person_id: r.person_id || null, note: r.note || '', category: r.category || '',
    date: r.date ? String(r.date).slice(0, 10) : core.todayISO(),
    due_date: r.due_date ? String(r.due_date).slice(0, 10) : '',
    deleted: !!r.deleted, created_at: r.created_at || new Date().toISOString(),
    updated_at: r.updated_at || new Date().toISOString(),
    row_version: Number(r.row_version || 1), sync_seq: r.sync_seq ?? null, dirty: false
  };
}

function upsertLocal(list, row) {
  const i = list.findIndex(x => x.id === row.id);
  if (i >= 0) list[i] = { ...list[i], ...row }; else list.push(row);
}

async function applyRemote(entity, row, opts = {}) {
  if (!row || !row.id) return;
  if (entity === 'person') {
    const next = personFromRemote(row);
    const cur = await store.get('people', next.id);
    if (!opts.force && !core.shouldApplyRemote(cur, next) && cur && cur.dirty) {
      // تعديل محلي لم يُرفع: لا نطمسه، لكن نحفظ نسخة السحابة للدمج لاحقًا
      await store.put('people', { ...next, dirty: true, pending_remote: next });
      upsertLocal(app.data.people, { ...next, dirty: true });
      return;
    }
    await store.put('people', next);
    upsertLocal(app.data.people, next);
  } else if (entity === 'transaction') {
    const next = txFromRemote(row);
    const cur = await store.get('transactions', next.id);
    if (!opts.force && cur && cur.dirty) {
      await store.put('transactions', { ...next, dirty: true, pending_remote: next });
      upsertLocal(app.data.transactions, { ...next, dirty: true });
      return;
    }
    await store.put('transactions', next);
    upsertLocal(app.data.transactions, next);
  }
}

/* ---------------- الطابور ---------------- */
async function enqueue(entity, entityId, op, data, baseVersion) {
  const ops = await store.getAll('outbox');
  const fresh = {
    op_id: core.uuid(), entity, entity_id: entityId, op,
    data: data || {}, base_version: Number(baseVersion || 0),
    client_updated_at: new Date().toISOString(),
    attempts: 0, created_at: new Date().toISOString(), blocked: false, synced: false
  };
  const merged = core.mergeOutbox(ops, fresh);
  await store.replaceOutbox(merged);
  await engine?.refreshPending();
  engine?.queue('mutation');
}

/* ---------------- عمليات الحفظ ---------------- */
function currentPlan() {
  const sub = app.data.subscription;
  return (sub && sub.plan) ? sub.plan : { id: 'free', max_people: 20, max_tx_per_month: 100, features: { export_csv: false } };
}

function checkPeopleLimit() {
  const plan = currentPlan();
  if (!plan.max_people) return null;
  const count = core.alive(app.data.people).length;
  if (count >= plan.max_people) {
    return `وصلت للحد الأقصى (${plan.max_people} شخصًا) في باقتك الحالية — قم بالترقية إلى مسار برو`;
  }
  return null;
}

function checkTxLimit() {
  const plan = currentPlan();
  if (!plan.max_tx_per_month) return null;
  const monthPrefix = core.todayISO().slice(0, 7);
  const count = core.alive(app.data.transactions).filter(t => String(t.created_at || t.date || '').startsWith(monthPrefix)).length;
  if (count >= plan.max_tx_per_month) {
    return `وصلت للحد الأقصى (${plan.max_tx_per_month} معاملة هذا الشهر) في باقتك الحالية — قم بالترقية إلى مسار برو`;
  }
  return null;
}

app.savePerson = async (fd, existing) => {
  if (!existing) {
    const limitErr = checkPeopleLimit();
    if (limitErr) {
      ui.toast(limitErr);
      ui.subscriptionSheet(app);
      return false;
    }
  }
  const name = String(fd.get('name') || '').trim();
  if (!name) throw new Error('أدخل الاسم');
  const now = new Date().toISOString();
  const row = {
    id: existing ? existing.id : core.uuid(),
    user_id: api.userId(),
    name,
    phone: String(fd.get('phone') || '').trim(),
    type: fd.get('type') === 'supplier' ? 'supplier' : 'customer',
    email: String(fd.get('email') || '').trim(),
    note: String(fd.get('note') || '').trim(),
    archived: false, deleted: false,
    created_at: existing ? existing.created_at : now,
    updated_at: now,
    row_version: existing ? Number(existing.row_version || 1) : 0,
    dirty: true
  };
  await store.put('people', row);
  upsertLocal(app.data.people, row);
  await enqueue('person', row.id, 'upsert', {
    name: row.name, phone: row.phone, type: row.type, email: row.email,
    note: row.note, archived: false, created_at: row.created_at
  }, existing ? existing.row_version : 0);
  rerender();
  ui.toast(existing ? 'تم تعديل الشخص — يُزامن تلقائيًا' : 'تمت إضافة الشخص — يُزامن تلقائيًا');
  return true;
};

app.deletePerson = async (id) => {
  const p = app.data.people.find(x => x.id === id);
  if (!p) return;
  if (!confirm('حذف هذا الشخص؟ ستُخفى حركاته من القوائم، وقد تُرفض العملية إن كان له رصيد.')) return;
  const now = new Date().toISOString();
  await store.put('people', { ...p, deleted: true, archived: true, dirty: true, updated_at: now });
  upsertLocal(app.data.people, { ...p, deleted: true, archived: true, dirty: true, updated_at: now });
  await enqueue('person', id, 'delete', { id }, p.row_version);
  rerender();
  ui.toast('تم حذف الشخص محليًا وسيُزامن');
};

app.saveTx = async (fd, kind, existing) => {
  if (!existing) {
    const limitErr = checkTxLimit();
    if (limitErr) {
      ui.toast(limitErr);
      ui.subscriptionSheet(app);
      return false;
    }
  }
  const amount = core.num(fd.get('amount'));
  if (!(amount > 0)) throw new Error('أدخل مبلغًا صحيحًا أكبر من صفر');
  const personId = fd.get('person_id') || null;
  if (['debt', 'payment'].includes(kind) && !personId) throw new Error('اختر الشخص');
  if (kind === 'payment') {
    const p = app.data.people.find(x => x.id === personId);
    if (!p) throw new Error('الشخص المختار غير موجود');
    const err = core.validatePayment(app.data.transactions, p, amount, existing);
    if (err) throw new Error(err);
  }
  const now = new Date().toISOString();
  const row = {
    id: existing ? existing.id : core.uuid(),
    user_id: api.userId(),
    kind,
    amount,
    person_id: personId,
    note: String(fd.get('note') || '').trim(),
    category: String(fd.get('category') || '').trim(),
    date: fd.get('date') || core.todayISO(),
    due_date: fd.get('due_date') ? String(fd.get('due_date')).slice(0, 10) : '',
    deleted: false,
    created_at: existing ? existing.created_at : now,
    updated_at: now,
    row_version: existing ? Number(existing.row_version || 1) : 0,
    dirty: true
  };
  await store.put('transactions', row);
  upsertLocal(app.data.transactions, row);
  await enqueue('transaction', row.id, 'upsert', {
    kind: row.kind, amount: row.amount, person_id: row.person_id, note: row.note,
    category: row.category, date: row.date, due_date: row.due_date || '', created_at: row.created_at
  }, existing ? existing.row_version : 0);
  rerender();
  ui.toast(existing ? 'تم تعديل المعاملة' : 'تم حفظ المعاملة — تُزامن تلقائيًا');
  return true;
};

app.deleteTx = async (id) => {
  const t = app.data.transactions.find(x => x.id === id);
  if (!t) return;
  const guard = core.canDeleteDebt(app.data.transactions, t);
  if (guard) { ui.toast(guard); return; }
  if (!confirm('حذف هذه المعاملة؟ سيُعاد حساب الرصيد من السجل المتبقي.')) return;
  const now = new Date().toISOString();
  await store.put('transactions', { ...t, deleted: true, dirty: true, updated_at: now });
  upsertLocal(app.data.transactions, { ...t, deleted: true, dirty: true, updated_at: now });
  await enqueue('transaction', id, 'delete', { id }, t.row_version);
  rerender();
  ui.toast('تم الحذف محليًا وسيُزامن');
};

app.saveProfile = async (fd) => {
  // دمج الحقول الموجودة فقط حتى لا يطمس نموذج جزئي بقية الإعدادات
  const has = k => typeof fd.has === 'function' ? fd.has(k) : fd.get(k) !== null;
  app.data.profile = {
    ...app.data.profile,
    name: has('name') ? (String(fd.get('name') || '').trim() || 'مستخدم مسار') : app.data.profile.name,
    business: has('business') ? String(fd.get('business') || '').trim() : app.data.profile.business,
    mode: has('mode') ? (fd.get('mode') || 'business') : app.data.profile.mode
  };
  app.data.settings = {
    ...app.data.settings,
    whatsapp_country: has('whatsapp_country')
      ? (String(fd.get('whatsapp_country') || '').replace(/\D/g, '') || '967')
      : app.data.settings.whatsapp_country,
    opening: has('opening') ? core.num(fd.get('opening')) : app.data.settings.opening
  };
  await store.kvSet('profile', app.data.profile);
  await store.kvSet('settings', app.data.settings);
  await enqueue('profile', api.userId() || core.uuid(), 'upsert', {
    name: app.data.profile.name, business: app.data.profile.business, mode: app.data.profile.mode,
    whatsapp_country: app.data.settings.whatsapp_country, opening: app.data.settings.opening,
    avatar_url: app.data.profile.avatar_url || ''
  }, 0);
  rerender();
  ui.toast('تم حفظ الملف الشخصي');
  return true;
};

app.pickAvatar = async (file) => {
  if (!file) return;
  if (!file.type.startsWith('image/')) return ui.toast('اختر ملف صورة صالحًا');
  if (file.size > 10 * 1024 * 1024) return ui.toast('حجم الصورة كبير؛ الحد الأقصى 10 ميجابايت');
  try {
    const dataUrl = await new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => {
        const max = 512;
        const scale = Math.min(1, max / Math.max(img.width, img.height));
        const c = document.createElement('canvas');
        c.width = Math.round(img.width * scale);
        c.height = Math.round(img.height * scale);
        c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
        resolve(c.toDataURL('image/jpeg', 0.82));
      };
      img.onerror = reject;
      img.src = URL.createObjectURL(file);
    });
    app.data.profile.avatar_data = dataUrl;
    await store.kvSet('profile', app.data.profile);
    rerender();
    ui.toast('تم حفظ الصورة على الجهاز؛ ستُرفع عند عودة الاتصال');
    // محاولة الرفع فورًا إن كنا متصلين
    if (api.isOnline() && api.sessionValid()) {
      try {
        const up = await api.uploadAvatar(dataUrl, api.userId());
        if (up) {
          app.data.profile.avatar_url = up.url || '';
          await store.kvSet('profile', app.data.profile);
          await enqueue('profile', api.userId(), 'upsert', {
            name: app.data.profile.name, business: app.data.profile.business, mode: app.data.profile.mode,
            whatsapp_country: app.data.settings.whatsapp_country, opening: app.data.settings.opening,
            avatar_url: up.path
          }, 0);
          rerender();
        }
      } catch (e) { ui.toast('الصورة محفوظة محليًا؛ تعذر رفعها الآن'); }
    }
  } catch (e) {
    ui.toast('تعذر قراءة الصورة');
  }
};

app.shareWhatsApp = (p) => {
  const b = core.balanceOf(app.data.transactions, p);
  const lines = core.alive(app.data.transactions).filter(t => t.person_id === p.id)
    .sort((a, c) => String(a.date).localeCompare(String(c.date)))
    .map(t => `${core.fmtDate(t.date)} — ${core.KIND_LABEL[t.kind] || t.kind}: ${core.money(t.amount)}${t.note ? ' (' + t.note + ')' : ''}`)
    .join('\n');
  const msg = `كشف حساب — مسار\nالاسم: ${p.name}\n${p.phone ? 'الهاتف: ' + p.phone + '\n' : ''}${lines ? lines + '\n' : ''}الرصيد الحالي: ${core.money(Math.abs(b))}\nالحالة: ${b > 0 ? 'مستحق لي' : b < 0 ? 'مستحق عليّ' : 'رصيد صفر'}\nكل حساب له مسار واضح`;
  let phone = String(p.phone || '').replace(/\D/g, '');
  if (phone.startsWith('0')) phone = (app.data.settings.whatsapp_country || '967') + phone.slice(1);
  window.open('https://wa.me/' + (phone || '') + '?text=' + encodeURIComponent(msg), '_blank');
};

/* ---------------- تصدير / استعادة ---------------- */
function download(blob, name) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}
function exportJSON() {
  const payload = {
    version: 3, exported_at: new Date().toISOString(),
    profile: app.data.profile, settings: app.data.settings,
    people: core.alive(app.data.people), transactions: core.alive(app.data.transactions)
  };
  download(new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' }), 'masar-backup-' + core.todayISO() + '.json');
  ui.toast('تم تجهيز النسخة الاحتياطية');
}
function exportCSV() {
  const plan = currentPlan();
  if (plan.features && plan.features.export_csv === false) {
    ui.toast('تصدير CSV متاح في باقة مسار برو — يمكنك الترقية الآن');
    ui.subscriptionSheet(app);
    return;
  }
  const rows = [['kind', 'person', 'amount', 'date', 'due_date', 'category', 'note']];
  for (const t of core.alive(app.data.transactions)) {
    const p = app.data.people.find(x => x.id === t.person_id);
    rows.push([t.kind, p ? p.name : '', t.amount, t.date, t.due_date || '', t.category || '', t.note || '']);
  }
  const csv = '\ufeff' + rows.map(r => r.map(v => '"' + String(v ?? '').replace(/"/g, '""') + '"').join(',')).join('\r\n');
  download(new Blob([csv], { type: 'text/csv;charset=utf-8' }), 'masar-transactions-' + core.todayISO() + '.csv');
  ui.toast('تم تصدير CSV');
}

async function restoreJSON(file) {
  const text = await file.text();
  let x;
  try { x = JSON.parse(text); } catch (e) { return ui.toast('ملف غير صالح'); }
  if (!x || !Array.isArray(x.people) || !Array.isArray(x.transactions)) return ui.toast('الملف لا يحتوي على قوائم الأشخاص والمعاملات');
  if (!confirm('سيتم دمج محتويات النسخة مع بياناتك الحالية. هل تريد المتابعة؟')) return;
  const peopleMap = new Map();
  for (const raw of x.people) {
    if (!raw || !String(raw.name || '').trim()) continue;
    const oldId = String(raw.id || '');
    const id = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(oldId) ? oldId : core.uuid();
    peopleMap.set(oldId, id);
    const now = new Date().toISOString();
    const row = {
      id, user_id: api.userId(), name: String(raw.name).trim(), phone: String(raw.phone || ''),
      type: raw.type === 'supplier' ? 'supplier' : 'customer', email: String(raw.email || ''),
      note: String(raw.note || ''), archived: false, deleted: false,
      created_at: raw.created_at || now, updated_at: now, row_version: 0, dirty: true
    };
    await store.put('people', row);
    upsertLocal(app.data.people, row);
    await enqueue('person', id, 'upsert', {
      name: row.name, phone: row.phone, type: row.type, email: row.email, note: row.note,
      archived: false, created_at: row.created_at
    }, 0);
  }
  for (const raw of x.transactions) {
    if (!raw || !core.KINDS.includes(raw.kind)) continue;
    const amount = core.num(raw.amount);
    if (!(amount > 0)) continue;
    const id = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(String(raw.id || '')) ? raw.id : core.uuid();
    const now = new Date().toISOString();
    const row = {
      id, user_id: api.userId(), kind: raw.kind, amount,
      person_id: raw.person_id ? (peopleMap.get(String(raw.person_id)) || raw.person_id) : null,
      note: String(raw.note || ''), category: String(raw.category || ''),
      date: raw.date || core.todayISO(), due_date: raw.due_date || '',
      deleted: false, created_at: raw.created_at || now, updated_at: now, row_version: 0, dirty: true
    };
    await store.put('transactions', row);
    upsertLocal(app.data.transactions, row);
    await enqueue('transaction', id, 'upsert', {
      kind: row.kind, amount: row.amount, person_id: row.person_id, note: row.note,
      category: row.category, date: row.date, due_date: row.due_date || '', created_at: row.created_at
    }, 0);
  }
  rerender();
  ui.toast('تمت الاستعادة — ستُزامن تلقائيًا');
}

/* ---------------- المزامنة ---------------- */
async function initEngine() {
  if (engine) return engine;
  engine = createSyncEngine({
    store,
    api,
    applyRemote,
    onState: () => {
      const bar = document.querySelector('.syncbar b');
      const badge = document.getElementById('syncBadge');
      const st = engine.state;
      if (badge) {
        badge.textContent = st.pending ? `${st.pending} بانتظار المزامنة` : st.status === 'synced' ? 'متزامن' : st.status === 'offline' ? 'دون اتصال' : st.status === 'error' ? 'خطأ في المزامنة' : 'جاهز';
        badge.style.background = st.status === 'synced' ? '#16845B1a' : st.status === 'error' ? '#C628281a' : '#D977061a';
        badge.style.color = st.status === 'synced' ? '#16845B' : st.status === 'error' ? '#C62828' : '#9A6700';
      }
      if (bar && document.querySelector('.syncbar')) rerender();
    },
    onConflicts: list => { if (list && list.length) ui.toast('تم دمج تغييرات من جهاز آخر (' + list.length + ')'); }
  });
  return engine;
}

async function loadLocal() {
  const [people, txs, profile, settings, subscription] = await Promise.all([
    store.getAll('people'), store.getAll('transactions'),
    store.kvGet('profile', null), store.kvGet('settings', null),
    store.kvGet('subscription', null)
  ]);
  app.data.people = (people || []).sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  app.data.transactions = (txs || []).sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  app.data.profile = { ...DEFAULT_PROFILE, ...(profile || {}) };
  app.data.settings = { ...DEFAULT_SETTINGS, ...(settings || {}) };
  app.data.subscription = subscription || null;
}

app.refreshSubscription = async () => {
  if (!api.isOnline() || !api.sessionValid()) return app.data.subscription;
  try {
    const res = await api.rpc('masar_get_my_subscription', {});
    if (res) {
      app.data.subscription = res;
      await store.kvSet('subscription', res);
      rerender();
    }
  } catch (e) {}
  return app.data.subscription;
};

app.startTrial = async () => {
  if (!api.isOnline()) return ui.toast('تفعيل التجربة يتطلب اتصالًا بالإنترنت');
  try {
    const res = await api.rpc('masar_activate_trial', {});
    if (res) {
      app.data.subscription = res;
      await store.kvSet('subscription', res);
      ui.toast('تم تفعيل تجربة مسار برو لمدة 14 يومًا ✓');
      ui.subscriptionSheet(app);
      rerender();
    }
  } catch (e) {
    ui.toast(api.errorMessage(e.message));
  }
};

app.requestPlan = async (planId, ref, note) => {
  if (!api.isOnline()) return ui.toast('إرسال طلب الترقية يتطلب اتصالًا بالإنترنت');
  try {
    await api.rpc('masar_request_subscription', {
      p_plan_id: planId,
      p_payment_ref: String(ref || '').trim(),
      p_note: String(note || '').trim()
    });
    await app.refreshSubscription();
    ui.toast('تم استلام طلب الترقية بنجاح ✓');
    ui.subscriptionSheet(app);
  } catch (e) {
    ui.toast(api.errorMessage(e.message));
  }
};

/* ---------------- الشاشات ---------------- */
function showApp() {
  document.getElementById('auth').hidden = true;
  document.getElementById('appShell').hidden = false;
  const sp = document.getElementById('splash');
  if (sp && !sp.classList.contains('hide')) { sp.classList.add('hide'); setTimeout(() => sp.remove(), 700); }
}
function showAuth() {
  document.getElementById('auth').hidden = false;
  document.getElementById('appShell').hidden = true;
  const sp = document.getElementById('splash');
  if (sp && !sp.classList.contains('hide')) { sp.classList.add('hide'); setTimeout(() => sp.remove(), 700); }
}

function setAuthMode(m) {
  authMode = m;
  document.getElementById('fName').hidden = m !== 'register';
  document.getElementById('fPass2').hidden = m !== 'register';
  document.getElementById('authTitle').textContent = m === 'login' ? 'تسجيل الدخول' : m === 'register' ? 'إنشاء حساب جديد' : 'استعادة كلمة المرور';
  document.getElementById('authSub').textContent = m === 'login' ? 'أدخل بياناتك للوصول إلى حساباتك.'
    : m === 'register' ? 'أنشئ حسابًا لحفظ بياناتك في السحابة.'
      : 'أدخل بريدك وسنرسل لك رابط إعادة التعيين.';
  document.getElementById('authSubmit').textContent = m === 'login' ? 'دخول' : m === 'register' ? 'إنشاء الحساب' : 'إرسال الرابط';
  document.getElementById('toRegister').hidden = m !== 'login';
  document.getElementById('toForgot').hidden = m !== 'login';
  document.getElementById('toLogin').hidden = m === 'login';
  ui.authMessage('');
}

async function doAuth(e) {
  e.preventDefault();
  const fd = new FormData(e.currentTarget);
  const email = String(fd.get('email') || '').trim();
  const pass = String(fd.get('password') || '');
  const name = String(fd.get('name') || '').trim();
  const pass2 = String(fd.get('password2') || '');
  if (!/^[^\s@]+@[^\s@]+\.[a-zA-Z]{2,}$/.test(email)) return ui.authMessage('أدخل بريدًا إلكترونيًا صحيحًا');
  if (!api.isOnline() && authMode !== 'login') return ui.authMessage('إنشاء الحساب يحتاج اتصالًا بالإنترنت');
  if (authMode === 'register') {
    if (name.length < 2) return ui.authMessage('أدخل الاسم');
    if (pass.length < 6) return ui.authMessage('كلمة المرور يجب أن تكون 6 أحرف على الأقل');
    if (pass !== pass2) return ui.authMessage('كلمتا المرور غير متطابقتين');
  }
  if (authMode === 'login' && pass.length < 1) return ui.authMessage('أدخل كلمة المرور');
  ui.setAuthBusy(true);
  try {
    if (authMode === 'forgot') {
      await api.authFetch('/auth/v1/recover', { email, gotrue_meta_security: {} });
      ui.authMessage('تم إرسال رابط إعادة التعيين إلى بريدك ✓', true);
      return;
    }
    if (authMode === 'login') {
      await api.signIn(email, pass);
      ui.authMessage('');
      await bootApp();
    } else {
      const r = await api.signUp(email, pass, name);
      if (r.needsConfirm) return ui.authMessage('تم إنشاء الحساب ✓ — راجع بريدك لتأكيد الحساب ثم سجّل الدخول.', true);
      ui.authMessage('');
      await bootApp();
    }
  } catch (err) {
    ui.authMessage(api.authErrorMessage(err.message || String(err)));
  } finally {
    ui.setAuthBusy(false, authMode === 'login' ? 'دخول' : authMode === 'register' ? 'إنشاء الحساب' : 'إرسال الرابط');
  }
}

async function bootApp() {
  await loadLocal();
  showApp();
  rerender();
  await initEngine();
  if (!api.sessionValid()) {
    engine.state.status = 'anon';
  } else {
    engine.start();
    app.refreshSubscription().catch(() => {});
    orgMod.loadOrgContext(app).then(() => { accMod.loadAccountingData(app).catch(() => {}); tradeMod.loadTradeData(app).catch(() => {}); finMod.loadFinanceData(app).catch(() => {}); subMod.loadOrgSubscription(app).catch(() => {}); rerender(); }).catch(() => {});
  }
  const overdueAmt = app.overdue();
  if (overdueAmt > 0) {
    setTimeout(() => ui.toast(`تنبيه: لديك ديون متأخرة بقيمة ${core.money(overdueAmt)}`, 4000), 900);
  }
  booted = true;
}

/* ---------------- الأحداث ---------------- */
function bindEvents() {
  document.getElementById('authForm').addEventListener('submit', doAuth);
  document.getElementById('toRegister').onclick = () => setAuthMode('register');
  document.getElementById('toForgot').onclick = () => setAuthMode('forgot');
  document.getElementById('toLogin').onclick = () => setAuthMode('login');
  document.getElementById('close').onclick = () => ui.closeModal();
  document.getElementById('profileBtn').onclick = () => ui.profileForm(app);
  document.getElementById('restoreFile').onchange = e => {
    const f = e.target.files && e.target.files[0];
    if (f) restoreJSON(f);
    e.target.value = '';
  };

  document.addEventListener('click', async e => {
    const t = e.target;
    if (t.closest('[data-close]')) { ui.closeModal(); return; }

    const nav = t.closest('[data-nav]');
    if (nav) { app.route = nav.dataset.nav; rerender(); window.scrollTo({ top: 0, behavior: 'smooth' }); return; }

    const act = t.closest('[data-action]');
    if (act) {
      const a = act.dataset.action;
      if (a === 'person') ui.personForm(app, null);
      else if (a === 'profile') ui.profileForm(app);
      else if (['debt', 'payment', 'expense', 'income', 'cash_in', 'cash_out'].includes(a)) ui.txForm(app, a);
      return;
    }

    const dat = t.closest('[data-act]');
    if (dat) {
      const a = dat.dataset.act;
      if (a === 'profile') ui.profileForm(app);
      else if (a === 'accounting') { accMod.openAccountingSheet(app); accMod.loadAccountingData(app).catch(() => {}); }
      else if (a === 'trade') { tradeMod.openTradeSheet(app); tradeMod.loadTradeData(app).catch(() => {}); }
      else if (a === 'finance') { finMod.openFinanceSheet(app); finMod.loadFinanceData(app).catch(() => {}); }
      else if (a === 'statements') { finMod.openStatementsSheet(app); finMod.loadFinanceData(app).catch(() => {}); }
      else if (a === 'aging') { stmtMod.openAgingReport(app); }
      else if (a === 'lang') {
        const html = document.documentElement;
        const nextDir = html.dir === 'rtl' ? 'ltr' : 'rtl';
        html.dir = nextDir;
        html.lang = nextDir === 'rtl' ? 'ar' : 'en';
        ui.toast(nextDir === 'rtl' ? 'تم التبديل إلى العربية (RTL)' : 'Switched to LTR');
        rerender();
      }
      else if (a === 'subscription') {
        if (app.orgCtx && app.orgCtx.active_org) {
          subMod.openSubscriptionSheet(app).catch(e => ui.toast(api.errorMessage(e.message)));
          subMod.loadOrgSubscription(app).then(() => rerender()).catch(() => {});
        } else {
          ui.subscriptionSheet(app);
          app.refreshSubscription().catch(() => {});
        }
      }
      else if (a === 'sync-panel') ui.syncPanel(app);
      else if (a === 'backup' || a === 'export') exportJSON();
      else if (a === 'csv') exportCSV();
      else if (a === 'restore') document.getElementById('restoreFile').click();
      else if (a === 'whatsapp') {
        ui.openForm({
          title: 'مشاركة واتساب',
          body: `<p class="muted">يفتح واتساب برسالة كشف حساب جاهزة، وأنت من يضغط الإرسال.</p>
            <label class="field"><span>مفتاح الدولة</span><input name="whatsapp_country" inputmode="numeric" value="${ui.esc(app.data.settings.whatsapp_country || '967')}"></label>`,
          submit: 'حفظ',
          onSubmit: fd => app.saveProfile(fd)
        });
        // اسم الحقل يختلف عن نموذج الملف الشخصي: نضيف الاسم تحفظًا
        const f = document.getElementById('modalForm');
        if (f && !f.querySelector('[name="name"]')) {
          const hidden = document.createElement('input');
          hidden.type = 'hidden'; hidden.name = 'name'; hidden.value = app.data.profile.name || 'مستخدم مسار';
          f.appendChild(hidden);
        }
      }
      else if (a === 'install') doInstall();
      else if (a === 'logout') {
        const s = app.syncState();
        if (s.pending && !confirm('لديك ' + s.pending + ' تغييرًا لم يُزامن بعد. تسجيل الخروج سيبقيها محفوظة على هذا الجهاز فقط. متابعة؟')) return;
        await api.signOutRemote();
        if (engine) engine.stop();
        engine = null; booted = false;
        showAuth(); setAuthMode('login');
        ui.toast('تم تسجيل الخروج');
      }
      else if (a === 'resync') {
        await store.kvSet('sync_cursor', 0);
        const r = await engine?.syncNow('manual');
        ui.toast(r && r.ok ? 'تمت المزامنة' : 'تعذرت المزامنة: ' + (r && r.error ? r.error : 'تحقق من الاتصال'));
        rerender();
      }
      else if (a === 'wipe') {
        if (!confirm('مسح كل بيانات الحساب؟ سيبقى الحساب نفسه.') || !confirm('تأكيد نهائي: لا يمكن التراجع إلا من نسخة احتياطية.')) return;
        await enqueue('wipe', core.uuid(), 'upsert', {}, 0);
        await store.clear('people'); await store.clear('transactions');
        app.data.people = []; app.data.transactions = [];
        ui.closeModal(); rerender();
        ui.toast('تم المسح محليًا وسيُزامن');
      }
      return;
    }

    const openP = t.closest('[data-open-person]');
    if (openP) {
      const p = app.data.people.find(x => x.id === openP.dataset.openPerson);
      if (p) ui.personDetails(app, p);
      return;
    }
    const addTx = t.closest('[data-add-tx]');
    if (addTx) { ui.closeModal(); ui.txForm(app, addTx.dataset.addTx, addTx.dataset.pid); return; }

    const editP = t.closest('[data-edit-person]');
    if (editP) {
      const p = app.data.people.find(x => x.id === editP.dataset.editPerson);
      ui.closeModal();
      if (p) ui.personForm(app, p);
      return;
    }
    const delP = t.closest('[data-del-person]');
    if (delP) { ui.closeModal(); app.deletePerson(delP.dataset.delPerson); return; }

    const wa = t.closest('[data-wa]');
    if (wa) {
      const p = app.data.people.find(x => x.id === wa.dataset.wa);
      if (p) app.shareWhatsApp(p);
      return;
    }

    const editTx = t.closest('[data-edit-tx]');
    if (editTx) {
      const tx = app.data.transactions.find(x => x.id === editTx.dataset.editTx);
      if (tx) ui.txForm(app, tx.kind, tx.person_id, tx);
      return;
    }
    const delTx = t.closest('[data-del-tx]');
    if (delTx) { app.deleteTx(delTx.dataset.delTx); return; }

    if (t.closest('#syncNowBtn')) {
      const r = await engine?.syncNow('button');
      ui.toast(r && r.ok ? 'تمت المزامنة ✓' : 'تعذرت المزامنة: ' + (r && r.error ? r.error : r && r.offline ? 'لا يوجد اتصال' : 'تحقق من إعدادات الحساب'));
      return;
    }
    if (t.closest('#quickAddFab')) { ui.quickAddSheet(app); return; }
    if (t.closest('#notifBtn')) {
      if (app.orgCtx && app.orgCtx.active_org) subMod.openSubscriptionSheet(app).catch(e => ui.toast(api.errorMessage(e.message)));
      else ui.toast('لا توجد إشعارات جديدة');
      return;
    }
    if (t.closest('#hideBalances')) { app.hide = !app.hide; rerender(); return; }
    if (t.closest('#installBarBtn') || t.closest('#install')) { doInstall(); return; }
    if (t.closest('[data-start-trial]')) { app.startTrial(); return; }
    if (t.closest('[data-org-new]')) { orgMod.openOnboardingForm(app); return; }
    if (t.closest('[data-org-migrate]')) { orgMod.migrateLegacy(app).catch(e => ui.toast(api.errorMessage(e.message))); return; }
    if (t.closest('[data-org-add-branch]')) { orgMod.openAddBranchForm(app); return; }
    if (t.closest('[data-org-add-wh]')) { orgMod.openAddWarehouseForm(app); return; }
    if (t.closest('[data-org-add-rate]')) { orgMod.openAddRateForm(app); return; }
    const accView = t.closest('[data-acc-view]');
    if (accView) {
      const v = accView.dataset.accView;
      if (v === 'coa') accMod.openCoaSheet(app);
      else if (v === 'journals') accMod.openJournalsSheet(app);
      else if (v === 'trial') accMod.openTrialBalance(app).catch(e => ui.toast(api.errorMessage(e.message)));
      return;
    }
    if (t.closest('[data-acc-new-acct]')) { accMod.openNewAccountForm(app); return; }
    if (t.closest('[data-acc-new-je]')) { accMod.openNewJournalForm(app); return; }
    const accPost = t.closest('[data-acc-post]');
    if (accPost) { accMod.postJournal(app, accPost.dataset.accPost).catch(e => ui.toast(api.errorMessage(e.message))); return; }
    const accRev = t.closest('[data-acc-rev]');
    if (accRev) { accMod.reverseJournal(app, accRev.dataset.accRev).catch(e => ui.toast(api.errorMessage(e.message))); return; }
    const accLedger = t.closest('[data-acc-ledger]');
    if (accLedger) { accMod.openAccountLedger(app, accLedger.dataset.accLedger, accLedger.dataset.accName).catch(e => ui.toast(api.errorMessage(e.message))); return; }

    const tradeView = t.closest('[data-trade-view]');
    if (tradeView) {
      const v = tradeView.dataset.tradeView;
      if (v === 'partners') tradeMod.openPartnersSheet(app);
      else if (v === 'items') tradeMod.openItemsSheet(app);
      else if (v === 'sales') tradeMod.openSalesSheet(app);
      else if (v === 'purchases') tradeMod.openPurchasesSheet(app);
      return;
    }
    if (t.closest('[data-trade-new-partner]')) { tradeMod.openNewPartnerForm(app); return; }
    const pStmt = t.closest('[data-trade-partner-stmt]');
    if (pStmt) { tradeMod.openPartnerStatement(app, pStmt.dataset.tradePartnerStmt); return; }
    const printSale = t.closest('[data-trade-print-sale]');
    if (printSale) { tradeMod.printSaleInvoice(app, printSale.dataset.tradePrintSale, printSale.dataset.mode || 'a4'); return; }
    const printPur = t.closest('[data-trade-print-pur]');
    if (printPur) { tradeMod.printPurchaseInvoice(app, printPur.dataset.tradePrintPur, printPur.dataset.mode || 'a4'); return; }
    if (t.closest('[data-trade-new-item]')) { tradeMod.openNewItemForm(app); return; }
    if (t.closest('[data-trade-new-sale]')) { tradeMod.openNewSaleForm(app); return; }
    if (t.closest('[data-trade-new-pur]')) { tradeMod.openNewPurchaseForm(app); return; }
    const postSale = t.closest('[data-trade-post-sale]');
    if (postSale) { tradeMod.postSale(app, postSale.dataset.tradePostSale).catch(e => ui.toast(api.errorMessage(e.message))); return; }
    const postPur = t.closest('[data-trade-post-pur]');
    if (postPur) { tradeMod.postPurchase(app, postPur.dataset.tradePostPur).catch(e => ui.toast(api.errorMessage(e.message))); return; }

    const newV = t.closest('[data-fin-new-v]');
    if (newV) { finMod.openNewVoucherForm(app, newV.dataset.finNewV); return; }
    if (t.closest('[data-fin-adj]')) { finMod.openStockAdjustForm(app); return; }
    const postV = t.closest('[data-fin-post-v]');
    if (postV) { finMod.postVoucher(app, postV.dataset.finPostV).catch(e => ui.toast(api.errorMessage(e.message))); return; }
    const printV = t.closest('[data-fin-print-v]');
    if (printV) { finMod.printVoucher(app, printV.dataset.finPrintV, printV.dataset.mode || 'a4'); return; }
    const reqPlan = t.closest('[data-req-plan]');
    if (reqPlan) { ui.requestPlanForm(app, reqPlan.dataset.reqPlan, reqPlan.dataset.planName); return; }
    const subUp = t.closest('[data-sub-upgrade]');
    if (subUp) { subMod.openUpgradeForm(app, subUp.dataset.subUpgrade, subUp.dataset.subName, subUp.dataset.subM, subUp.dataset.subY); return; }
    const subPay = t.closest('[data-sub-pay]');
    if (subPay) { subMod.openPaymentProofForm(app, subPay.dataset.subPay, subPay.dataset.subAmt, subPay.dataset.subNo); return; }
    if (t.closest('[data-sub-ticket]')) { subMod.openSupportTicketForm(app); return; }

    const pf = t.closest('[data-pfilter]');
    if (pf) { app.pFilter = pf.dataset.pfilter; rerender(); return; }
    const tf = t.closest('[data-tfilter]');
    if (tf) { app.tFilter = tf.dataset.tfilter; rerender(); return; }
  });

  document.addEventListener('input', e => {
    if (e.target.id === 'peopleSearch') { app.query.people = e.target.value; rerender(); }
    if (e.target.id === 'txSearch') { app.query.tx = e.target.value; rerender(); }
  });

  window.addEventListener('online', () => {
    if (!api.sessionValid()) return;
    engine?.syncNow('online').catch(() => {});
    ui.toast('تمت استعادة الاتصال — جارٍ المزامنة');
  });
  window.addEventListener('offline', () => {
    ui.toast('دون اتصال — الحفظ مستمر على هذا الجهاز');
    rerender();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && booted && api.sessionValid()) engine?.queue('visible');
  });
  window.addEventListener('beforeunload', () => { engine?.stop(); });

  window.addEventListener('beforeinstallprompt', e => {
    e.preventDefault();
    deferredInstall = e;
    document.querySelectorAll('#installBar,#installRow').forEach(el => { if (el) el.hidden = false; });
  });
  window.addEventListener('appinstalled', () => {
    deferredInstall = null;
    document.querySelectorAll('#installBar,#installRow').forEach(el => { if (el) el.hidden = true; });
    ui.toast('تم تثبيت مسار ✓');
  });

  if (window.Capacitor && window.Capacitor.isNativePlatform && window.Capacitor.isNativePlatform()) {
    const capPlugins = window.Capacitor.Plugins || {};
    if (capPlugins.StatusBar) {
      capPlugins.StatusBar.setBackgroundColor({ color: '#190019' }).catch(() => {});
    }
    if (capPlugins.App) {
      capPlugins.App.addListener('backButton', () => {
        const modal = document.getElementById('modal');
        if (modal && modal.open) { ui.closeModal(); return; }
        if (app.route !== 'home') { app.route = 'home'; rerender(); return; }
        capPlugins.App.exitApp();
      });
    }
  }
}

async function doInstall() {
  if (app.standalone()) return ui.toast('مسار مثبّت بالفعل ✓');
  if (deferredInstall) {
    try { deferredInstall.prompt(); await deferredInstall.userChoice; } catch (e) {}
    deferredInstall = null;
    return;
  }
  const ios = /iphone|ipad|ipod/i.test(navigator.userAgent);
  ui.openSheet({
    title: 'تثبيت مسار',
    body: `<div class="hint">التثبيت يجعل مسار تطبيقًا مستقلًا بأيقونة، ويعمل بدون إنترنت. يحتاج التثبيت فتح الصفحة عبر HTTPS.</div>
      <div class="steps">
        <div class="step"><span class="n">1</span><div><b>${ios ? 'افتح المسار في Safari' : 'افتح قائمة المتصفح ⋮'}</b><small>${ios ? 'متصفحات أخرى لا تدعم التثبيت على iOS.' : 'أو أيقونة التثبيت في شريط العنوان.'}</small></div></div>
        <div class="step"><span class="n">2</span><div><b>${ios ? 'اضغط زر المشاركة ⬆' : 'اختر «تثبيت التطبيق»'}</b><small>${ios ? 'ثم «إضافة إلى الشاشة الرئيسية».' : 'أو «إضافة إلى الشاشة الرئيسية».'}</small></div></div>
        <div class="step"><span class="n">3</span><div><b>أكّد الإضافة</b><small>ستظهر أيقونة مسار مع تطبيقاتك.</small></div></div>
      </div>`,
    footer: `<button type="button" class="btn" data-close>تم</button>`
  });
}

/* ---------------- الإقلاع ---------------- */
async function boot() {
  api.loadSession();
  bindEvents();
  await new Promise(r => setTimeout(r, 1400));
  if (api.sessionValid()) await bootApp();
  else { showAuth(); setAuthMode('login'); }

  if ('serviceWorker' in navigator && /^https?:$/.test(location.protocol)) {
    window.addEventListener('load', () => navigator.serviceWorker.register('./sw.js').catch(() => {}));
  }
}

boot();
export default app;
