// Service worker: makes the app installable and opens it fast / offline.
// Only this site's own files are cached; game and account calls always go live.
const CACHE = 'wild-deuce-v19';
const FILES = ['./', './index.html', './admin.html', './style.css', './common.js', './config.js',
  './manifest.webmanifest', './admin.webmanifest', './icon.svg', './icon-192.png', './icon-512.png'];

self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(FILES))); self.skipWaiting(); });
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(k => Promise.all(k.filter(x => x !== CACHE).map(x => caches.delete(x)))));
  self.clients.claim();
});
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin) return;   // Supabase, fonts, CDN: untouched
  e.respondWith(fetch(e.request, { cache: 'no-cache' }).then(res => {                                 // network first → updates show at once
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); }
    return res;
  }).catch(() => caches.match(e.request).then(hit => hit || caches.match('./index.html'))));
});
