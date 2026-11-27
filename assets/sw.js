importScripts(
	"https://storage.googleapis.com/workbox-cdn/releases/7.3.0/workbox-sw.js",
);

const CACHE_VERSION = "__CACHE_VERSION__";
const PAGE_CACHE = "lumiverse-pages";
const HOME_CACHE = "lumiverse-home";
const COVER_CACHE = "lumiverse-covers";
const PERSISTENT_CACHES = new Set([PAGE_CACHE, HOME_CACHE, COVER_CACHE]);
const { routing, strategies, expiration, precaching, core, cacheableResponse } =
	workbox;

core.skipWaiting();
core.clientsClaim();

self.addEventListener("activate", (event) => {
	event.waitUntil(
		caches
			.keys()
			.then((keys) =>
				Promise.all(
					keys
						.filter(
								(k) =>
									k.startsWith("lumiverse-") &&
									!PERSISTENT_CACHES.has(k) &&
									!k.includes(CACHE_VERSION),
						)
						.map((k) => caches.delete(k)),
				),
			),
	);
});

precaching.precacheAndRoute([
	{ url: "/", revision: CACHE_VERSION },
	{ url: "/lumiverse.js", revision: CACHE_VERSION },
	{ url: "/lumiverse.css", revision: CACHE_VERSION },
	{ url: "/lumiverse.svg", revision: CACHE_VERSION },
	{ url: "/manifest.json", revision: CACHE_VERSION },
]);

routing.registerRoute(
	({ request }) => request.destination === "script",
	new strategies.NetworkFirst({
		cacheName: `lumiverse-scripts-${CACHE_VERSION}`,
		plugins: [
			new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
		],
	}),
);

routing.registerRoute(
	({ request }) => request.mode === "navigate",
	new strategies.StaleWhileRevalidate({
		cacheName: `lumiverse-shell-${CACHE_VERSION}`,
		plugins: [
			{
				async handlerDidError() {
					return precaching.matchPrecache("/");
				},
			},
		],
	}),
);

routing.registerRoute(
	({ url }) => url.pathname.startsWith("/api/reader/image"),
	new strategies.CacheFirst({
		cacheName: PAGE_CACHE,
		plugins: [
			new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
		],
	}),
);

routing.registerRoute(
	({ url }) => url.pathname.startsWith("/api/image/"),
	new strategies.NetworkFirst({
		cacheName: COVER_CACHE,
		networkTimeoutSeconds: 0.75,
		plugins: [
			new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
			new expiration.ExpirationPlugin({
				maxAgeSeconds: 7 * 24 * 60 * 60,
				maxEntries: 400,
			}),
		],
	}),
);

const homeDataStrategy = new strategies.NetworkFirst({
	cacheName: HOME_CACHE,
	networkTimeoutSeconds: 0.75,
	plugins: [
		new cacheableResponse.CacheableResponsePlugin({ statuses: [0, 200] }),
		new expiration.ExpirationPlugin({ maxEntries: 100 }),
	],
});

routing.registerRoute(
	({ url }) =>
		url.pathname === "/api/stream/dashboard" ||
		url.pathname.startsWith("/api/series/metadata"),
	homeDataStrategy,
);

function isHomePost(url) {
	if (url.pathname === "/api/series/on-deck") {
		return url.searchParams.get("pageNumber") === "1" && url.searchParams.get("pageSize") === "10";
	}
	if (url.pathname === "/api/series/recently-added-v2") {
		return url.searchParams.get("pageNumber") === "1" && url.searchParams.get("pageSize") === "10";
	}
	if (url.pathname === "/api/series/recently-updated-series") {
		return url.searchParams.get("pageNumber") === "1" && url.searchParams.get("pageSize") === "10";
	}
	return url.pathname === "/api/series/all-v2" &&
		url.searchParams.get("pageNumber") === "0" &&
		url.searchParams.get("pageSize") === "10";
}

async function homePostHandler({ request, event }) {
	const cache = await caches.open(HOME_CACHE);
	// Cache API entries must use GET requests, while these read-only Kavita
	// endpoints currently use POST.
	const cacheKey = new Request(request.url, { method: "GET" });
	const cached = await cache.match(cacheKey);
	const network = fetch(request.clone()).then((response) => {
		if (response.ok) {
			event.waitUntil(cache.put(cacheKey, response.clone()).catch(() => {}));
		}
		return response;
	});
	event.waitUntil(network.catch(() => {}));

	const timeout = new Promise((resolve) => setTimeout(() => resolve(null), 750));
	try {
		const response = await Promise.race([network, timeout]);
		if (response) return response;
		if (cached) return cached;
		return await network;
	} catch (error) {
		if (cached) return cached;
		throw error;
	}
}

routing.registerRoute(
	({ url }) => isHomePost(url),
	homePostHandler,
	"POST",
);

routing.registerRoute(
	({ url }) =>
		url.pathname.startsWith("/api/reader/chapter-info") ||
		url.pathname.startsWith("/api/reader/chapter-detail") ||
		url.pathname.startsWith("/api/reader/get-progress"),
	new strategies.StaleWhileRevalidate({
		cacheName: `lumiverse-api-${CACHE_VERSION}`,
		plugins: [new expiration.ExpirationPlugin({ maxAgeSeconds: 30 * 60 })],
	}),
);

routing.registerRoute(
	({ url }) =>
		url.pathname.startsWith("/api/series/metadata") ||
		url.pathname.startsWith("/api/stream/"),
	new strategies.StaleWhileRevalidate({
		cacheName: `lumiverse-api-${CACHE_VERSION}`,
		plugins: [new expiration.ExpirationPlugin({ maxAgeSeconds: 60 * 60 })],
	}),
);

routing.registerRoute(
	({ url }) =>
		url.pathname.startsWith("/api/series/series-detail") ||
		url.pathname.startsWith("/api/series/on-deck"),
	new strategies.NetworkFirst(),
);

routing.registerRoute(
	({ url, request }) =>
		url.pathname.startsWith("/api/account") ||
		url.pathname.startsWith("/api/lumiverse") ||
		url.pathname.startsWith("/api/health") ||
		request.method !== "GET",
	new strategies.NetworkOnly(),
);

routing.setDefaultHandler(new strategies.NetworkOnly());
