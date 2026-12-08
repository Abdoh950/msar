/* مسار — محرّك المزامنة: طابور صادر (Outbox) + سحب تدريجي + إعادة محاولة بتباعد */
import { backoffMs } from './core.js';

const PULL_LIMIT = 0;

export function createSyncEngine({ store, api, applyRemote, onState, onConflicts }) {
  const state = {
    status: 'idle',        // idle | syncing | synced | offline | error | anon
    pending: 0,
    message: '',
    lastSync: null,
    cursor: 0,
    conflicts: 0
  };
  let running = null;
  let timer = null;
  let debounce = null;
  let stopped = false;

  function emit(patch) {
    Object.assign(state, patch || {});
    if (onState) { try { onState({ ...state }); } catch (e) {} }
  }

  async function refreshPending() {
    const ops = await store.getAll('outbox');
    emit({ pending: (ops || []).length });
    return (ops || []).length;
  }

  function schedule(ms) {
    if (stopped) return;
    clearTimeout(timer);
    timer = setTimeout(() => { syncNow('timer').catch(() => {}); }, Math.max(1500, ms));
  }

  function markOffline() {
    emit({ status: 'offline', message: 'وضع عدم الاتصال — كل شيء يُحفظ على الجهاز' });
  }

  async function pushOnce(log) {
    const ops = await store.pendingOps();
    if (!ops.length) return { pushed: 0, blocked: false };
    const batch = ops.filter(o => !o.blocked).slice(0, 40);
    if (!batch.length) return { pushed: 0, blocked: true };

    const payload = batch.map(o => ({
      op_id: o.op_id,
      entity: o.entity,
      entity_id: o.entity_id,
      op: o.op,
      data: o.data || {},
      base_version: Number(o.base_version || 0),
      client_updated_at: o.client_updated_at || new Date().toISOString()
    }));

    let results;
    try {
      results = await api.rpc('masar_sync_push', {
        p_ops: payload,
        p_device: log.device || null
      });
    } catch (e) {
      const msg = api.errorMessage ? api.errorMessage(e.message) : e.message;
      if (e && (e.code === 'OFFLINE' || e.status === 0)) { markOffline(); return { pushed: 0, blocked: true, offline: true }; }
      for (const o of batch) {
        const next = { ...o, attempts: Number(o.attempts || 0) + 1, last_error: msg };
        if (next.attempts >= 6) next.blocked = true;
        await store.putOp(next);
        log.errors.push(`${o.entity}/${o.entity_id}: ${msg}`);
      }
      emit({ status: 'error', message: msg, pending: ops.length });
      return { pushed: 0, blocked: true, error: msg };
    }

    const list = Array.isArray(results) ? results : (results && results.results) || [];
    let pushed = 0;
    for (const o of batch) {
      const r = list.find(x => x && x.op_id === o.op_id) || null;
      if (!r) { await store.delOp(o.op_id); pushed++; continue; }
      const status = String(r.status || 'ok').toLowerCase();
      if (status === 'ok') {
        await store.delOp(o.op_id);
        pushed++;
        if (r.row) await applyRemote(r.entity || o.entity, r.row, { force: true });
      } else if (status === 'conflict') {
        await store.delOp(o.op_id);
        pushed++;
        if (r.row) await applyRemote(r.entity || o.entity, r.row, { force: true });
        log.conflicts.push({ entity: o.entity, entity_id: o.entity_id, message: r.message || 'تعارض في النسخة' });
      } else {
        const next = { ...o, attempts: Number(o.attempts || 0) + 1, last_error: r.message || 'خطأ غير معروف' };
        if (next.attempts >= 6 || status === 'fatal') next.blocked = true;
        await store.putOp(next);
        log.errors.push(`${o.entity}/${o.entity_id}: ${next.last_error}`);
      }
    }
    return { pushed, blocked: false };
  }

  async function pullOnce() {
    const cursor = Number((await store.kvGet('sync_cursor', 0)) || 0);
    const res = await api.rpc('masar_sync_pull', { p_since: cursor });
    if (!res) return { applied: 0 };
    const people = Array.isArray(res.people) ? res.people : [];
    const txs = Array.isArray(res.transactions) ? res.transactions : [];
    let applied = 0;
    for (const row of people) { await applyRemote('person', row); applied++; }
    for (const row of txs) { await applyRemote('transaction', row); applied++; }
    if (res.profile) await store.kvSet('profile_remote', res.profile);
    if (typeof res.cursor === 'number' || typeof res.cursor === 'string') {
      await store.kvSet('sync_cursor', Number(res.cursor) || 0);
      emit({ cursor: Number(res.cursor) || 0 });
    }
    return { applied };
  }

  async function syncNow(reason = 'manual') {
    if (running) return running;
    if (!api.isOnline()) {
      await refreshPending();
      markOffline();
      schedule(20000);
      return { ok: false, offline: true };
    }
    if (!api.sessionValid()) {
      emit({ status: 'anon', message: 'غير مسجل الدخول — التغييرات محفوظة محليًا فقط' });
      await refreshPending();
      return { ok: false, anon: true };
    }
    running = (async () => {
      const log = { reason, device: await deviceId(), errors: [], conflicts: [], startedAt: Date.now() };
      emit({ status: 'syncing', message: 'جارٍ المزامنة…' });
      try {
        await pushOnce(log);
        await pullOnce();
        const pending = await refreshPending();
        emit({
          status: pending ? 'idle' : 'synced',
          message: pending ? `${pending} تغيير ينتظر الإرسال` : 'كل البيانات متزامنة',
          lastSync: Date.now(),
          conflicts: log.conflicts.length
        });
        if (log.conflicts.length && onConflicts) onConflicts(log.conflicts);
        if (pending) schedule(15000); else schedule(120000);
        return { ok: true, pushed: log.pushed || 0, pending };
      } catch (e) {
        const msg = api.errorMessage ? api.errorMessage(e.message) : (e.message || 'خطأ');
        if (e && (e.code === 'OFFLINE' || e.status === 0)) {
          markOffline();
          schedule(15000);
          return { ok: false, offline: true };
        }
        const raw = String((e && e.message) || '').toLowerCase();
        if (e && e.status === 404 || raw.includes('does not exist') || raw.includes('could not find the function') || raw.includes('schema cache')) {
          emit({ status: 'idle', message: 'محفوظ محليًا · بانتظار تفعيل دوال المزامنة في Supabase' });
          return { ok: false, unconfigured: true };
        }
        emit({ status: 'error', message: msg });
        schedule(backoffMs(2));
        return { ok: false, error: msg };
      } finally {
        running = null;
      }
    })();
    return running;
  }

  function queue(reason) {
    clearTimeout(debounce);
    debounce = setTimeout(() => { syncNow(reason || 'debounce').catch(() => {}); }, 700);
  }

  async function deviceId() {
    let id = await store.kvGet('device_id', null);
    if (!id) {
      id = (globalThis.crypto && crypto.randomUUID) ? crypto.randomUUID() : String(Date.now()) + Math.random().toString(16).slice(2);
      await store.kvSet('device_id', id);
    }
    return id;
  }

  function start() {
    stopped = false;
    refreshPending().then(() => syncNow('boot')).catch(() => {});
    return state;
  }

  function stop() { stopped = true; clearTimeout(timer); clearTimeout(debounce); }

  return { state, start, stop, syncNow, queue, refreshPending, schedule, deviceId, pullOnce };
}
