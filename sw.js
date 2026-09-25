importScripts(
  'https://storage.googleapis.com/workbox-cdn/releases/7.3.0/workbox-sw.js'
);

const CACHE_VERSION = '__CACHE_VERSION__';
const PAGE_CACHE = 'lumiverse-pages';
const { routing, strategies, expiration, precaching, core, cacheableResponse } = workbox;

core.skipWaiting();
core.clientsClaim();

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys().then(keys =>
      Promise.all(
        keys
          .filter(k =>
            k.startsWith('lumiverse-') &&
            k !== PAGE_CACHE &&
            !k.includes(CACHE_VERSION)
          )
          .map(k => caches.delete(k))
      )
    )
  );
});

precaching.precacheAndRoute([
  { url: '/', revision: CACHE_VERSION },
  { url: '/lumiverse.js', revision: CACHE_VERSION },
  { url: '/lumiverse.css', revision: CACHE_VERSION },
  { url: '/lumiverse.svg', revision: CACHE_VERSION },
  { url: '/manifest.json', revision: CACHE_VERSION },
]);

routing.registerRoute(
  ({ request }) => request.mode === 'navigate',
  new strategies.StaleWhileRevalidate({
    cacheName: `lumiverse-shell-${CACHE_VERSION}`,
    plugins: [
      {
        async handlerDidError() {
          return precaching.matchPrecache('/');
        },
      },
    ],
  })
);

routing.registerRoute(
  ({ url }) =>
    url.pathname.startsWith('/api/reader/image'),
  new strategies.StaleWhileRevalidate({
    cacheName: PAGE_CACHE,
    plugins: [
      new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
    ],
  })
);

routing.registerRoute(
  ({ url }) =>
    url.pathname.startsWith('/api/image/'),
  new strategies.StaleWhileRevalidate({
    cacheName: `lumiverse-images-${CACHE_VERSION}`,
    plugins: [
      new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
      new expiration.ExpirationPlugin({
        maxAgeSeconds: 7 * 24 * 60 * 60,
        maxEntries: 400,
      }),
    ],
  })
);

routing.registerRoute(
  ({ url }) =>
    url.pathname.startsWith('/api/reader/chapter-info') ||
    url.pathname.startsWith('/api/reader/chapter-detail') ||
    url.pathname.startsWith('/api/reader/get-progress'),
  new strategies.StaleWhileRevalidate({
    cacheName: `lumiverse-api-${CACHE_VERSION}`,
    plugins: [
      new expiration.ExpirationPlugin({ maxAgeSeconds: 30 * 60 }),
    ],
  })
);

routing.registerRoute(
  ({ url }) =>
    url.pathname.startsWith('/api/series/metadata') ||
    url.pathname.startsWith('/api/stream/'),
  new strategies.StaleWhileRevalidate({
    cacheName: `lumiverse-api-${CACHE_VERSION}`,
    plugins: [
      new expiration.ExpirationPlugin({ maxAgeSeconds: 60 * 60 }),
    ],
  })
);

routing.registerRoute(
  ({ url }) =>
    url.pathname.startsWith('/api/series/series-detail') ||
    url.pathname.startsWith('/api/series/on-deck'),
  new strategies.NetworkFirst()
);

routing.registerRoute(
  ({ url, request }) =>
    url.pathname.startsWith('/api/account') ||
    url.pathname.startsWith('/api/lumiverse') ||
    url.pathname.startsWith('/api/health') ||
    request.method !== 'GET',
  new strategies.NetworkOnly()
);

routing.setDefaultHandler(new strategies.NetworkOnly());
