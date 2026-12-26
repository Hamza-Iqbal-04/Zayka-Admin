// web_kiosk/kiosk_image_sw.js
// Dedicated image-only Service Worker for Chowking Kiosk.
// NEVER intercepts HTML, JS, CSS, JSON, or canvaskit/ so app updates always
// load fresh while menu/category/banner images stay persistently cached on
// disk across category switches and reloads (Chrome, Safari, iPadOS).

const CACHE_NAME = 'chowking-kiosk-images-v3';
const MAX_ENTRIES = 350;

const IMAGE_HOSTS = [
  'firebasestorage.googleapis.com',
  'storage.googleapis.com',
  'lh3.googleusercontent.com',
  'googleusercontent.com',
];

const IMAGE_EXT_RE = /\.(png|jpe?g|webp|gif|avif)(\?|$)/i;

function isCacheableImageUrl(rawUrl) {
  try {
    const parsed = new URL(rawUrl, self.location.origin);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false;
    const host = parsed.hostname.toLowerCase();
    const matchesHost =
      IMAGE_HOSTS.some((h) => host === h || host.endsWith('.' + h)) ||
      host.endsWith('.firebasestorage.app') ||
      host.endsWith('.appspot.com');
    if (matchesHost && parsed.pathname.indexOf('/o/') !== -1) return true;
    if (matchesHost && IMAGE_EXT_RE.test(parsed.pathname + parsed.search)) return true;
    if (IMAGE_EXT_RE.test(parsed.pathname)) return true;
    return false;
  } catch (_) {
    return false;
  }
}

self.addEventListener('install', (event) => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(
        keys
          .filter((k) => k.startsWith('chowking-kiosk-images-') && k !== CACHE_NAME)
          .map((k) => caches.delete(k)),
      ),
    ).then(() => self.clients.claim()),
  );
});

async function trimCache(cache) {
  try {
    const keys = await cache.keys();
    if (keys.length <= MAX_ENTRIES) return;
    const excess = keys.length - MAX_ENTRIES;
    for (let i = 0; i < excess; i++) {
      await cache.delete(keys[i]);
    }
  } catch (_) {}
}

async function fetchAndStore(cache, request) {
  const url = typeof request === 'string' ? request : request.url;
  const sameOrigin = new URL(url, self.location.origin).origin === self.location.origin;

  try {
    const res = await fetch(url, { mode: sameOrigin ? 'same-origin' : 'cors' });
    if (res && (res.ok || res.type === 'opaque')) {
      await cache.put(url, res.clone());
      trimCache(cache);
      return res;
    }
  } catch (_) {}

  // Fallback to no-cors opaque fetch so Safari/iPadOS/Chrome still persist
  // cross-origin Firebase Storage images even without CORS headers.
  const opaqueRes = await fetch(url, { mode: 'no-cors' });
  if (opaqueRes && (opaqueRes.ok || opaqueRes.type === 'opaque')) {
    await cache.put(url, opaqueRes.clone());
    trimCache(cache);
  }
  return opaqueRes;
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  if (!isCacheableImageUrl(req.url)) return;

  event.respondWith(
    (async () => {
      const cache = await caches.open(CACHE_NAME);
      const cached = await cache.match(req.url, { ignoreVary: true });
      if (cached) return cached;
      try {
        return await fetchAndStore(cache, req);
      } catch (_) {
        return fetch(req);
      }
    })(),
  );
});

self.addEventListener('message', (event) => {
  const data = event.data || {};
  if (data.type === 'PRECACHE_IMAGES' && Array.isArray(data.urls)) {
    const urls = data.urls.filter((u) => typeof u === 'string' && isCacheableImageUrl(u));
    event.waitUntil(
      (async () => {
        const cache = await caches.open(CACHE_NAME);
        const batchSize = 4;
        for (let i = 0; i < urls.length; i += batchSize) {
          const slice = urls.slice(i, i + batchSize);
          await Promise.all(
            slice.map(async (u) => {
              try {
                const existing = await cache.match(u, { ignoreVary: true });
                if (!existing) {
                  await fetchAndStore(cache, u);
                }
              } catch (_) {}
            }),
          );
        }
      })(),
    );
  } else if (data.type === 'CLEAR_IMAGE_CACHE') {
    event.waitUntil(caches.delete(CACHE_NAME));
  }
});
