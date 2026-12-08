/* مسار — طبقة الاتصال بـ Supabase عبر fetch (بدون أي اعتماد على CDN) */
export const SUPABASE_URL = 'https://umdxktpnuobxuqrrvvku.supabase.co';
export const SUPABASE_KEY = 'sb_publishable_2wH0izeLr5JCoyt8uc2M2g_1fNzfUhx';
const SESSION_KEY = 'masar_session_v1';
const AVATAR_BUCKET = 'masar-avatars';

let session = null;

export function isOnline() {
  if (typeof navigator === 'undefined') return true;
  return navigator.onLine !== false;
}

export function loadSession() {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    session = raw ? JSON.parse(raw) : null;
  } catch (e) { session = null; }
  return session;
}

export function getSession() { return session || loadSession(); }

export function saveSession(s) {
  session = s || null;
  try {
    if (s) localStorage.setItem(SESSION_KEY, JSON.stringify(s));
    else localStorage.removeItem(SESSION_KEY);
  } catch (e) {}
  return session;
}

export function clearSession() { return saveSession(null); }

export function userId() {
  const s = getSession();
  return s && s.user ? s.user.id : null;
}

export function userEmail() {
  const s = getSession();
  return s && s.user ? s.user.email || '' : '';
}

export function sessionValid() {
  const s = getSession();
  return !!(s && s.access_token && s.user && s.user.id);
}

export function expiresAt() {
  const s = getSession();
  return s ? Number(s.expires_at || 0) : 0;
}

class ApiError extends Error {
  constructor(message, code, status) {
    super(message || 'خطأ غير معروف');
    this.name = 'ApiError';
    this.code = code || null;
    this.status = status || 0;
  }
}
export { ApiError };

async function parse(res) {
  const text = await res.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch (e) { data = text; }
  if (!res.ok) {
    const msg = (data && (data.message || data.error_description || data.error || data.msg)) || res.statusText;
    throw new ApiError(msg, data && (data.code || data.error_code), res.status);
  }
  return data;
}

function baseHeaders(extra) {
  return {
    apikey: SUPABASE_KEY,
    'Content-Type': 'application/json',
    ...extra
  };
}

export async function authFetch(path, body, method = 'POST') {
  if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
  const res = await fetch(SUPABASE_URL + path, {
    method,
    headers: baseHeaders(),
    body: body === undefined ? undefined : JSON.stringify(body)
  });
  return parse(res);
}

function normalizeAuth(payload) {
  if (!payload || !payload.access_token) return null;
  const expiresIn = Number(payload.expires_in || 3600);
  return {
    access_token: payload.access_token,
    refresh_token: payload.refresh_token,
    token_type: payload.token_type || 'bearer',
    expires_at: Date.now() + expiresIn * 1000,
    expires_in: expiresIn,
    user: payload.user || (getSession() && getSession().user) || null
  };
}

export async function signIn(email, password) {
  const data = await authFetch('/auth/v1/token?grant_type=password', { email, password });
  const s = normalizeAuth(data);
  if (!s) throw new ApiError('تعذر قراءة جلسة الدخول');
  return saveSession(s);
}

export async function signUp(email, password, name) {
  const data = await authFetch('/auth/v1/signup', { email, password, data: { name } });
  if (data && data.access_token) {
    const s = normalizeAuth(data);
    if (s) return { session: saveSession(s), needsConfirm: false };
  }
  return { session: null, needsConfirm: true };
}

export async function signOutRemote() {
  const s = getSession();
  if (s && s.access_token && isOnline()) {
    try {
      await fetch(SUPABASE_URL + '/auth/v1/logout', {
        method: 'POST',
        headers: baseHeaders({ Authorization: 'Bearer ' + s.access_token })
      });
    } catch (e) {}
  }
  clearSession();
}

let refreshing = null;
export async function refresh() {
  const s = getSession();
  if (!s || !s.refresh_token) throw new ApiError('انتهت الجلسة؛ سجّل الدخول مرة أخرى', 'SESSION_EXPIRED', 401);
  if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
  if (refreshing) return refreshing;
  refreshing = (async () => {
    try {
      const data = await authFetch('/auth/v1/token?grant_type=refresh_token', { refresh_token: s.refresh_token });
      const next = normalizeAuth(data);
      if (!next) throw new ApiError('انتهت الجلسة؛ سجّل الدخول مرة أخرى', 'SESSION_EXPIRED', 401);
      return saveSession(next);
    } finally {
      refreshing = null;
    }
  })();
  return refreshing;
}

async function token(force) {
  let s = getSession();
  if (!s) throw new ApiError('يجب تسجيل الدخول أولًا', 'AUTH_REQUIRED', 401);
  if (force || (s.expires_at && s.expires_at - Date.now() < 60000)) {
    if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
    try { s = await refresh(); } catch (e) {
      if (e && e.code === 'SESSION_EXPIRED') throw e;
      if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
      throw e;
    }
  }
  return s.access_token;
}

export async function authed(path, { method = 'GET', body, headers, prefer } = {}) {
  if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
  const run = async (tok) => {
    const res = await fetch(SUPABASE_URL + path, {
      method,
      headers: baseHeaders({
        Authorization: 'Bearer ' + tok,
        ...(prefer ? { Prefer: prefer } : {}),
        ...(headers || {})
      }),
      body: body === undefined ? undefined : JSON.stringify(body)
    });
    if (res.status === 401) return { retry: true };
    return { data: await parse(res), res };
  };
  let out = await run(await token(false));
  if (out.retry) out = await run(await token(true));
  if (out.retry) throw new ApiError('انتهت الجلسة؛ سجّل الدخول مرة أخرى', 'SESSION_EXPIRED', 401);
  return out.data;
}

export async function rpc(name, body = {}) {
  return authed('/rest/v1/rpc/' + name, { method: 'POST', body });
}

export async function upsertProfile(row) {
  return authed('/rest/v1/masar_profiles?on_conflict=user_id', {
    method: 'POST',
    body: [row],
    prefer: 'resolution=merge-duplicates,return=representation'
  });
}

function dataUrlToBlob(dataUrl) {
  const [meta, b64] = String(dataUrl).split(',');
  const mime = (meta.match(/data:([^;]+)/) || [])[1] || 'image/jpeg';
  const bin = atob(b64 || '');
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new Blob([bytes], { type: mime });
}

export async function uploadAvatar(dataUrl, uid) {
  if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
  if (!dataUrl || !dataUrl.startsWith('data:')) return null;
  const blob = dataUrlToBlob(dataUrl);
  const path = `${uid}/avatar.jpg`;
  const tok = await token(false);
  const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${AVATAR_BUCKET}/${path}`, {
    method: 'POST',
    headers: {
      apikey: SUPABASE_KEY,
      Authorization: 'Bearer ' + tok,
      'content-type': blob.type || 'image/jpeg',
      'x-upsert': 'true',
      'cache-control': '3600'
    },
    body: blob
  });
  if (!res.ok) {
    const txt = await res.text();
    throw new ApiError('تعذر رفع صورة الملف الشخصي: ' + txt, 'AVATAR_UPLOAD', res.status);
  }
  const signed = await authed(`/storage/v1/object/sign/${AVATAR_BUCKET}/${path}`, {
    method: 'POST',
    body: { expiresIn: 604800 }
  });
  const signedUrl = signed && signed.signedURL ? SUPABASE_URL + '/storage/v1' + signed.signedURL : null;
  return { path, url: signedUrl };
}

export async function uploadStorageFile(bucket, path, file) {
  if (!isOnline()) throw new ApiError('OFFLINE', 'OFFLINE', 0);
  if (!file) return null;
  const tok = await token(false);
  const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${bucket}/${path}`, {
    method: 'POST',
    headers: {
      apikey: SUPABASE_KEY,
      Authorization: 'Bearer ' + tok,
      'content-type': file.type || 'application/octet-stream',
      'x-upsert': 'true',
      'cache-control': '3600'
    },
    body: file
  });
  if (!res.ok) {
    const txt = await res.text();
    throw new ApiError('تعذر رفع الملف: ' + txt, 'STORAGE_UPLOAD', res.status);
  }
  return path;
}

export async function getSignedUrl(bucket, path, expiresIn = 3600) {
  if (!isOnline() || !path) return null;
  const signed = await authed(`/storage/v1/object/sign/${bucket}/${path}`, {
    method: 'POST',
    body: { expiresIn }
  });
  return signed && signed.signedURL ? SUPABASE_URL + '/storage/v1' + signed.signedURL : null;
}

export function authErrorMessage(raw) {
  const z = String(raw || '').toLowerCase();
  if (z.includes('invalid login credentials')) return 'البريد الإلكتروني أو كلمة المرور غير صحيحة';
  if (z.includes('already registered') || z.includes('already been registered') || z.includes('user already exists')) return 'هذا البريد مسجّل مسبقًا — استخدم تسجيل الدخول';
  if (z.includes('email not confirmed')) return 'لم يتم تأكيد البريد بعد — افتح رابط التأكيد ثم سجّل الدخول';
  if (z.includes('should be at least')) return 'كلمة المرور يجب أن تكون 6 أحرف على الأقل';
  if (z.includes('rate limit') || z.includes('too many')) return 'محاولات كثيرة — انتظر قليلًا ثم أعد المحاولة';
  if (z.includes('email') && z.includes('invalid')) return 'البريد الإلكتروني غير صالح — استخدم نطاقًا حقيقيًا مثل gmail.com';
  if (z.includes('schema cache') || z.includes('does not exist')) return 'الجداول أو الدوال ناقصة — نفّذ ملف التحديث masar_sync_migration.sql';
  if (z.includes('row-level security')) return 'سياسات RLS تمنع العملية — نفّذ ملف التحديث masar_sync_migration.sql';
  return raw || 'تعذر إتمام العملية';
}

export function errorMessage(raw) {
  const z = String(raw || '').toLowerCase();
  if (z.includes('payment_exceeds_balance')) return 'مبلغ السداد أكبر من الرصيد المستحق الحالي';
  if (z.includes('person_not_owned_by_user')) return 'الشخص المختار غير موجود في حسابك';
  if (z.includes('person_required')) return 'اختر شخصًا لهذه العملية';
  if (z.includes('amount_must_be_positive') || z.includes('amount_check')) return 'أدخل مبلغًا صحيحًا أكبر من صفر';
  if (z.includes('auth_required')) return 'انتهت الجلسة؛ سجّل الدخول مرة أخرى';
  if (z.includes('cannot_delete_debt')) return 'لا يمكن حذف هذا الدين لأن السدادات المسجلة ستتجاوز الديون المتبقية';
  if (z.includes('user_id_mismatch') || z.includes('not_authorized')) return 'رفضت قاعدة البيانات العملية لأسباب أمنية';
  if (z.includes('function') && z.includes('does not exist')) return 'دوال المزامنة غير مثبتة — نفّذ ملف masar_sync_migration.sql';
  if (z.includes('trial_already_used')) return 'لقد استخدمت الفترة التجريبية المجانية مسبقًا';
  if (z.includes('already_subscribed')) return 'لديك اشتراك نشط بالفعل';
  if (z.includes('invalid_plan')) return 'الباقة المختارة غير صالحة';
  if (z.includes('plan_limit_people')) return 'وصلت للحد الأقصى للأشخاص في باقتك الحالية — قم بالترقية إلى مسار برو';
  if (z.includes('plan_limit_tx')) return 'وصلت للحد الأقصى لمعاملات الشهر في باقتك الحالية — قم بالترقية إلى مسار برو';
  if (z.includes('journal_unbalanced')) return 'القيد غير متوازن: يجب أن يتساوى إجمالي المدين مع الدائن';
  if (z.includes('accounting_period_closed')) return 'الفترة المحاسبية مغلقة ولا يمكن الترحيل فيها';
  if (z.includes('invalid_or_group_account')) return 'لا يمكن الترحيل على حساب تجميعي أو موقوف';
  if (z.includes('permission_denied')) return 'ليس لديك صلاحية تنفيذ هذه العملية';
  if (z.includes('insufficient_stock')) return 'الكمية المتوفرة في المخزن غير كافية لإتمام البيع';
  if (z.includes('credit_sale_requires_partner')) return 'البيع الآجل يتطلب اختيار عميل';
  if (z.includes('invoice_cannot_be_posted')) return 'لا يمكن اعتماد هذه الفاتورة في حالتها الحالية';
  if (z.includes('coupon_invalid')) return 'رمز الكوبون غير صحيح أو غير نشط';
  if (z.includes('coupon_expired')) return 'انتهت صلاحية هذا الكوبون';
  if (z.includes('coupon_limit_reached')) return 'تم استنفاد الحد الأقصى لاستخدام هذا الكوبون';
  if (z.includes('platform_admin_required')) return 'هذه العملية متاحة لمسؤولي منصة مسار فقط';
  if (z.includes('failed to fetch') || z.includes('networkerror')) return 'تعذر الوصول إلى الشبكة';
  return raw || 'تعذر إتمام العملية';
}
