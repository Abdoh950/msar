/* مسار — مخزن محلي دائم على الجهاز (IndexedDB) */
const DB_NAME = 'masar_local';
const DB_VERSION = 3;
const STORES = ['kv', 'people', 'transactions', 'outbox'];

let dbPromise = null;
let memoryFallback = null; // آخر حل: ذاكرة مؤقتة إن كان IndexedDB معطلًا

function openDB() {
  if (dbPromise) return dbPromise;
  dbPromise = new Promise((resolve, reject) => {
    if (typeof indexedDB === 'undefined') return reject(new Error('IDB_UNAVAILABLE'));
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      // outbox يُفتح بمفتاح op_id (لا id) — نعيد إنشاءه إن كان من نسخة أقدم
      if (db.objectStoreNames.contains('outbox')) {
        const probe = req.transaction.objectStore('outbox');
        if (probe.keyPath !== 'op_id') db.deleteObjectStore('outbox');
      }
      for (const name of STORES) {
        if (!db.objectStoreNames.contains(name)) {
          db.createObjectStore(name, name === 'kv' ? undefined : (name === 'outbox' ? { keyPath: 'op_id' } : { keyPath: 'id' }));
        }
      }
      const outbox = req.transaction.objectStore('outbox');
      if (outbox && !outbox.indexNames.contains('entity_id')) {
        outbox.createIndex('entity_id', ['entity', 'entity_id'], { unique: false });
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error || new Error('IDB_OPEN_FAILED'));
    req.onblocked = () => reject(new Error('IDB_BLOCKED'));
  }).catch(err => {
    console.warn('IndexedDB غير متاح — استخدام الذاكرة المؤقتة', err);
    memoryFallback = { kv: new Map(), people: new Map(), transactions: new Map(), outbox: new Map() };
    return null;
  });
  return dbPromise;
}

function withStore(name, mode, fn) {
  return openDB().then(db => {
    if (!db) return fn(null);
    return new Promise((resolve, reject) => {
      const tx = db.transaction(name, mode);
      const os = tx.objectStore(name);
      let out;
      try { out = fn(os); } catch (e) { reject(e); return; }
      tx.oncomplete = () => resolve(out && out.__req ? out.__req.result : out);
      tx.onerror = () => reject(tx.error);
      tx.onabort = () => reject(tx.error || new Error('TX_ABORTED'));
    });
  });
}

function request(req) {
  return { __req: req };
}

export const store = {
  async kvGet(key, fallback = null) {
    const db = await openDB();
    if (!db) return memoryFallback.kv.has(key) ? memoryFallback.kv.get(key) : fallback;
    const v = await withStore('kv', 'readonly', os => request(os.get(key)));
    return v === undefined ? fallback : v;
  },
  async kvSet(key, value) {
    const db = await openDB();
    if (!db) { memoryFallback.kv.set(key, value); return value; }
    await withStore('kv', 'readwrite', os => request(os.put(value, key)));
    return value;
  },
  async kvDel(key) {
    const db = await openDB();
    if (!db) { memoryFallback.kv.delete(key); return; }
    await withStore('kv', 'readwrite', os => request(os.delete(key)));
  },

  async getAll(name) {
    const db = await openDB();
    if (!db) return [...memoryFallback[name].values()];
    const rows = await withStore(name, 'readonly', os => request(os.getAll()));
    return rows || [];
  },
  async get(name, id) {
    const db = await openDB();
    if (!db) return memoryFallback[name].get(id) || null;
    const row = await withStore(name, 'readonly', os => request(os.get(id)));
    return row === undefined ? null : row;
  },
  async put(name, row) {
    const db = await openDB();
    if (!db) { memoryFallback[name].set(row.id, row); return row; }
    await withStore(name, 'readwrite', os => request(os.put(row)));
    return row;
  },
  async bulkPut(name, rows) {
    if (!rows || !rows.length) return 0;
    const db = await openDB();
    if (!db) { rows.forEach(r => memoryFallback[name].set(r.id, r)); return rows.length; }
    await withStore(name, 'readwrite', os => { rows.forEach(r => os.put(r)); return rows.length; });
    return rows.length;
  },
  async del(name, id) {
    const db = await openDB();
    if (!db) { memoryFallback[name].delete(id); return; }
    await withStore(name, 'readwrite', os => request(os.delete(id)));
  },
  async clear(name) {
    const db = await openDB();
    if (!db) { memoryFallback[name].clear(); return; }
    await withStore(name, 'readwrite', os => request(os.clear()));
  },

  async pendingOps() {
    const ops = await this.getAll('outbox');
    return (ops || []).sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  },
  async putOp(op) {
    const db = await openDB();
    if (!db) { memoryFallback.outbox.set(op.op_id, op); return op; }
    await withStore('outbox', 'readwrite', os => request(os.put(op)));
    return op;
  },
  async delOp(opId) {
    const db = await openDB();
    if (!db) { memoryFallback.outbox.delete(opId); return; }
    await withStore('outbox', 'readwrite', os => request(os.delete(opId)));
  },
  async replaceOutbox(list) {
    const db = await openDB();
    if (!db) { memoryFallback.outbox.clear(); (list || []).forEach(o => memoryFallback.outbox.set(o.op_id, o)); return; }
    await withStore('outbox', 'readwrite', os => { os.clear(); (list || []).forEach(o => os.put(o)); });
  },
  async pendingFor(entity, entityId) {
    const ops = await this.getAll('outbox');
    return (ops || []).filter(o => o.entity === entity && o.entity_id === entityId);
  }
};

export default store;
