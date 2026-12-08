/* مسار — منطق حسابي نقي (بدون DOM) قابل للاختبار */
export const KINDS = ['debt', 'payment', 'expense', 'income', 'cash_in', 'cash_out'];
export const KIND_LABEL = {
  debt: 'دين', payment: 'سداد', expense: 'مصروف',
  income: 'إيراد', cash_in: 'إيداع صندوق', cash_out: 'سحب صندوق'
};

export function uuid() {
  if (globalThis.crypto && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
    const r = (Math.random() * 16) | 0;
    const v = c === 'x' ? r : (r & 0x3) | 0x8;
    return v.toString(16);
  });
}

export function num(v) {
  const n = Number(v);
  return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

export function todayISO(d = new Date()) {
  const p = n => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export function money(v) {
  const n = num(v);
  try {
    return n.toLocaleString('ar-YE', { minimumFractionDigits: 0, maximumFractionDigits: 2 }) + ' ر.ي';
  } catch (e) {
    return n.toFixed(2) + ' ر.ي';
  }
}

export function fmtDate(s) {
  if (!s) return '—';
  const d = new Date(String(s).slice(0, 10) + 'T00:00:00');
  if (Number.isNaN(d.getTime())) return String(s);
  try {
    return d.toLocaleDateString('ar-YE', { year: 'numeric', month: 'short', day: 'numeric' });
  } catch (e) {
    return String(s).slice(0, 10);
  }
}

export function alive(rows) {
  return (rows || []).filter(r => r && !r.deleted);
}

/* رصيد الشخص: العميل الدين يزيد له، المورد الدين يزيد عليه */
export function balanceOf(transactions, person) {
  if (!person) return 0;
  const raw = alive(transactions)
    .filter(t => t.person_id === person.id && (t.kind === 'debt' || t.kind === 'payment'))
    .reduce((a, t) => a + (t.kind === 'debt' ? num(t.amount) : -num(t.amount)), 0);
  return person.type === 'supplier' ? -raw : raw;
}

export function dueFor(transactions, person) {
  const b = balanceOf(transactions, person);
  return Math.max(b, 0);
}

export function totals(people, transactions) {
  let receivable = 0, payable = 0;
  for (const p of alive(people)) {
    const b = balanceOf(transactions, p);
    if (b > 0) receivable += b; else if (b < 0) payable += Math.abs(b);
  }
  return { receivable: num(receivable), payable: num(payable) };
}

export function overdue(people, transactions) {
  const t = todayISO();
  let sum = 0;
  for (const tx of alive(transactions)) {
    if (tx.kind !== 'debt' || !tx.due_date || String(tx.due_date).slice(0, 10) >= t) continue;
    const p = (people || []).find(x => x.id === tx.person_id);
    if (!p) continue;
    const b = Math.abs(balanceOf(transactions, p));
    if (b > 0) sum += Math.min(b, num(tx.amount));
  }
  return num(sum);
}

export function cashSummary(people, transactions, opening) {
  const list = alive(transactions);
  const sum = k => num(list.filter(t => t.kind === k).reduce((a, t) => a + num(t.amount), 0));
  const income = sum('income'), expense = sum('expense');
  const paymentsIn = num(list.filter(t => t.kind === 'payment').reduce((a, t) => {
    const p = (people || []).find(x => x.id === t.person_id);
    return a + (p && p.type === 'supplier' ? -num(t.amount) : num(t.amount));
  }, 0));
  const cashIn = sum('cash_in'), cashOut = sum('cash_out');
  return {
    opening: num(opening), income, expense, cashIn, cashOut,
    net: num(num(opening) + income - expense + paymentsIn + cashIn - cashOut)
  };
}

/* فحص السداد محليًا قبل الطلب (الخادم يتحقق مرة أخرى) */
export function validatePayment(transactions, person, amount, existing) {
  const a = num(amount);
  if (a <= 0) return 'أدخل مبلغًا صحيحًا أكبر من صفر';
  const restore = existing && existing.kind === 'payment' && existing.person_id === person.id ? num(existing.amount) : 0;
  const due = person.type === 'supplier'
    ? Math.max(-balanceOf(transactions, person), 0)
    : Math.max(balanceOf(transactions, person), 0);
  if (a > due + restore) return 'مبلغ السداد أكبر من الرصيد المستحق للشخص';
  return null;
}

export function canDeleteDebt(transactions, debt) {
  if (!debt || debt.kind !== 'debt') return null;
  const p = (transactions || []).find(t => t.person_id === debt.person_id && t.kind === 'payment');
  if (!p) return null;
  const rest = alive(transactions)
    .filter(t => t.person_id === debt.person_id && t.id !== debt.id && (t.kind === 'debt' || t.kind === 'payment'))
    .reduce((a, t) => a + (t.kind === 'debt' ? num(t.amount) : -num(t.amount)), 0);
  if (rest < 0) return 'لا يمكن حذف هذا الدين لأن السدادات المسجلة ستتجاوز الديون المتبقية';
  return null;
}

export function backoffMs(attempt) {
  const n = Math.max(1, Number(attempt) || 1);
  return Math.min(120000, 2000 * Math.pow(2, n - 1));
}

/* دمج عمليات الطابور: آخر نية للمستخدم هي التي تُرسل */
export function mergeOutbox(ops, op) {
  const list = (ops || []).filter(o => !(o.entity === op.entity && o.entity_id === op.entity_id));
  const prev = (ops || []).find(o => o.entity === op.entity && o.entity_id === op.entity_id);
  const merged = { ...op };
  if (prev) {
    merged.op_id = prev.op_id;          // حافظ على المعرّف ليبقى الطلب متكرر الأمان
    merged.attempts = 0;
    merged.created_at = prev.created_at || op.created_at;
  }
  if (op.op === 'delete' && prev && prev.op === 'upsert' && !prev.synced) {
    merged.op = 'delete';
    merged.data = { id: op.entity_id };
  }
  list.push(merged);
  return list;
}

export function shouldApplyRemote(localRow, remoteRow) {
  if (!remoteRow) return false;
  if (!localRow) return true;
  if (localRow.dirty) return false;                      // تعديل محلي لم يُرفع بعد
  const r = String(remoteRow.updated_at || ''), l = String(localRow.updated_at || '');
  return r >= l;
}

export function percentText(v) {
  return money(v);
}
