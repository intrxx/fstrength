"use strict";
// Keeps the whole app on the phone so it opens without a network. build.ps1
// fills in the two constants; a changed version makes phones fetch the update.
const VERSION = "__VERSION__";
const FILES = [/*__FILES__*/];
const PREFIX = "fstrength-";
const CACHE = PREFIX + VERSION;

self.addEventListener("install", (event) => {
	event.waitUntil((async () => {
		const cache = await caches.open(CACHE);
		await cache.addAll(FILES.map((file) => new Request(file, { cache: "reload" })));
		await self.skipWaiting();
	})());
});

self.addEventListener("activate", (event) => {
	event.waitUntil((async () => {
		for (const key of await caches.keys()) {
			// Other apps can share this origin, so only touch our own caches.
			if (key.startsWith(PREFIX) && key !== CACHE) await caches.delete(key);
		}
		await self.clients.claim();
	})());
});

self.addEventListener("fetch", (event) => {
	if (event.request.method !== "GET") return;
	event.respondWith((async () => {
		const cache = await caches.open(CACHE);
		return (await cache.match(event.request, { ignoreSearch: true })) || fetch(event.request);
	})());
});
