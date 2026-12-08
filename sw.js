/* مسار — عامل الخدمة: تخزين كامل للتطبيق، والعمل دون إنترنت */
const CACHE = 'masar-v22-official-logo';
const ASSETS = [
  './', './index.html', './manifest.json', './css/design-system.css', './css/styles.css',
  './js/app.js', './js/core.js', './js/store.js', './js/api.js', './js/sync.js', './js/ui.js',
  './js/modules/org.js', './js/modules/accounting.js', './js/modules/trade.js', './js/modules/finance.js', './js/modules/subscription.js',
  './js/modules/print.js', './js/modules/statement.js',
  './icon-192.png', './icon-512.png', './icon-maskable-512.png', './apple-touch-icon.png',
  './favicon.ico', './favicon-32.png', './icon-header-96.png', './logo-mark-transparent-512.png',
  './logo-lockup.png', './og-image.png', './splash-bg.png'
];

self.addEventListener('install', e => {
  e.waitUntil(
    caches.open(CACHE)
      .then(c => Promise.all(ASSETS.map(u => c.add(u).catch(() => null))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;          // لا نتدخل في طلبات Supabase (POST/RPC)
  let url;
  try { url = new URL(req.url); } catch (_) { return; }
  if (url.origin !== location.origin) return; // Supabase/CDN لا تُخزَّن هنا
  if (url.pathname.endsWith('/sw.js')) return;

  // ملفات الهيكل: من الشبكة أولًا مع رجوع للكاش حتى لا تعلق النسخة القديمة
  const shell = /\.(html|css|js|json)$/.test(url.pathname) || url.pathname.endsWith('/');
  if (shell) {
    e.respondWith(
      fetch(req).then(res => {
        if (res && res.status === 200 && res.type === 'basic') {
          const copy = res.clone();
          caches.open(CACHE).then(c => c.put(req, copy)).catch(() => {});
        }
        return res;
      }).catch(() => caches.match(req).then(hit => hit || caches.match('./index.html')))
    );
    return;
  }

  // الصور والأيقونات: من الكاش أولًا (تعمل دائمًا دون إنترنت)
  e.respondWith(
    caches.match(req).then(hit => hit || fetch(req).then(res => {
      if (res && res.status === 200 && res.type === 'basic') {
        const copy = res.clone();
        caches.open(CACHE).then(c => c.put(req, copy)).catch(() => {});
      }
      return res;
    }).catch(() => caches.match('./index.html')))
  );
});
