/* ============================================================================
   AutoBay — service worker (PWA app shell)
   Strategy:
     • Page navigations / shell HTML: NETWORK-FIRST (fresh page always wins;
       cache is only the offline fallback) so deploys reach users at once.
     • Static assets (manifest, config, icons): cache-first, filled at
       runtime on first successful fetch.
     • Supabase traffic (REST / Auth / Realtime / Storage): ALWAYS network.
       API responses contain live marketplace + account data and are never
       cached.
     • Other cross-origin GETs: network-first, cache as offline fallback.
   Bump SHELL_CACHE whenever the shell files change to force an update.
   ============================================================================ */

const SHELL_CACHE = 'autobay-shell-v3';
const SHELL_FILES = [
    './',
    './index.html',
    './manifest.json',
    './supabase-config.js',
    './logo-header.png',
    './icon-192.png',
    './icon-512.png'
];

self.addEventListener('install', (event) => {
    event.waitUntil(
        caches.open(SHELL_CACHE)
            // Individual failures (e.g. an icon not uploaded yet) must not
            // block installation, so add files one by one and ignore errors.
            .then((cache) => Promise.all(
                SHELL_FILES.map((file) =>
                    cache.add(file).catch(() => { /* shell file optional */ })
                )
            ))
            .then(() => self.skipWaiting())
    );
});

self.addEventListener('activate', (event) => {
    event.waitUntil(
        caches.keys()
            .then((keys) => Promise.all(
                keys.filter((k) => k !== SHELL_CACHE).map((k) => caches.delete(k))
            ))
            .then(() => self.clients.claim())
    );
});

self.addEventListener('fetch', (event) => {
    const request = event.request;
    if (request.method !== 'GET') return; // writes always go to the network

    const url = new URL(request.url);

    // Supabase API / Auth / Realtime / Storage — network only, never cached.
    if (url.hostname.endsWith('.supabase.co') || url.hostname.endsWith('.supabase.in')) {
        return; // let the browser handle it normally
    }

    // Page navigations and the shell HTML — network-first, so a fresh
    // deploy always reaches the user; the cached shell is only the
    // offline fallback.
    if (request.mode === 'navigate' || url.pathname.endsWith('/') || url.pathname.endsWith('/index.html')) {
        event.respondWith(
            fetch(request).then((response) => {
                if (response && response.status === 200) {
                    const copy = response.clone();
                    caches.open(SHELL_CACHE).then((cache) => cache.put('./index.html', copy));
                }
                return response;
            }).catch(() => caches.match('./index.html', { ignoreSearch: true }))
        );
        return;
    }

    // Static assets — cache-first, then network (and cache it).
    event.respondWith(
        caches.match(request, { ignoreSearch: true }).then((cached) => {
            if (cached) return cached;
            return fetch(request).then((response) => {
                // Cache successful basic/cors responses for next time.
                if (response && (response.status === 200 || response.type === 'opaque')) {
                    const copy = response.clone();
                    caches.open(SHELL_CACHE).then((cache) => cache.put(request, copy));
                }
                return response;
            }).catch(() => {
                // Offline fallback for page navigations: the cached shell.
                if (request.mode === 'navigate') {
                    return caches.match('./index.html', { ignoreSearch: true });
                }
                throw new Error('offline and not cached');
            });
        })
    );
});
