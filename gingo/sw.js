// GINGO service worker — makes the site installable and opens fast.
// Live data comes from Supabase; only the app shell is cached.
const CACHE = 'gingo-v4';
const SHELL = ['./', './index.html', './style.css', './app.js', './gingo-api.js', './manifest.webmanifest',
  './icons/icon-192.png', './icons/icon-512.png', './icons/apple-touch-icon.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin) return;
  if (url.pathname.includes('/api/') || url.pathname.endsWith('/events') || url.pathname.includes('/admin') || url.pathname.endsWith('/config.js')) return;
  // network first (always fresh when online), cache as fallback when offline
  e.respondWith(
    fetch(e.request).then(res => {
      if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); }
      return res;
    }).catch(() => caches.match(e.request).then(r => r || caches.match('./index.html')))
  );
});

// push from Supabase (notify-gingo): new card order, even when the app is closed
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (err) { d = { title: 'GINGO', body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || 'GINGO', {
    body: d.body || '', icon: 'icons/icon-192.png', badge: 'icons/favicon-32.png',
    tag: d.tag || undefined, renotify: !!d.tag, vibrate: [200, 100, 200], data: { url: d.url || 'admin.html' },
  }));
});

// tapping a notification opens the admin page
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    const w = list.find(c => c.url.includes('/admin'));
    return w ? w.focus() : clients.openWindow((e.notification.data && e.notification.data.url) || 'admin.html');
  }));
});
