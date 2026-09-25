import { Ok, Error } from "../gleam.mjs";

const PAGE_CACHE = "lumiverse-pages";

function errorMessage(error) {
  return error instanceof globalThis.Error ? error.message : String(error);
}

function withTimeout(url, options, timeoutMs) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  return fetch(url, { ...options, signal: controller.signal }).finally(() => {
    clearTimeout(timeout);
  });
}

async function waitForServiceWorker() {
  if (typeof navigator === "undefined" || !navigator.serviceWorker) return;
  try {
    await navigator.serviceWorker.ready;
  } catch (_) {
  }
}

export function fetchPage(url, callback) {
  (async () => {
    try {
      await waitForServiceWorker();
      const response = await withTimeout(url, {}, 20000);
      if (!response.ok) throw new globalThis.Error(`Page request failed (${response.status})`);
      // Consume the body so the download is complete before Gleam advances.
      await response.blob();
      callback(new Ok(undefined));
    } catch (error) {
      callback(new Error(errorMessage(error)));
    }
  })();
}

function isReaderPage(request, chapterId) {
  const url = new URL(request.url);
  return (
    url.pathname.startsWith("/api/reader/image") &&
    url.searchParams.get("chapterId") === String(chapterId)
  );
}

export function deleteCachedPages(chapterId, callback) {
  (async () => {
    try {
      const cache = await caches.open(PAGE_CACHE);
      const requests = await cache.keys();
      await Promise.all(
        requests
          .filter(request => isReaderPage(request, chapterId))
          .map(request => cache.delete(request)),
      );
      callback(new Ok(undefined));
    } catch (error) {
      callback(new Error(errorMessage(error)));
    }
  })();
}

export function postProgress(token, body, callback) {
  (async () => {
    try {
      const headers = {
        Accept: "application/json",
        "Content-Type": "application/json",
      };
      if (token) headers.Authorization = `Bearer ${token}`;
      const response = await withTimeout("/api/reader/progress", {
        method: "POST",
        headers,
        body,
      }, 10000);
      if (!response.ok) throw new globalThis.Error(`Progress request failed (${response.status})`);
      callback(new Ok(undefined));
    } catch (error) {
      callback(new Error(errorMessage(error)));
    }
  })();
}

export function isOnline() {
  return navigator.onLine !== false;
}

export function watchOnline(callback) {
  window.addEventListener("online", callback);
}
