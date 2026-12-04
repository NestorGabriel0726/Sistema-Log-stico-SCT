// Dedicated local simulation scope. No push, notificationclick, fetch,
// storage, provider subscription or business data.
self.addEventListener('install', event => event.waitUntil(self.skipWaiting()));
self.addEventListener('message', event => {
  if (self.location.hostname !== '127.0.0.1' || !event.source ||
      typeof event.source.url !== 'string' || event.ports.length !== 1) return;
  try { if (new URL(event.source.url).origin !== self.location.origin) return; }
  catch (_) { return; }
  const data = event.data;
  if (data === null || typeof data !== 'object' || Object.keys(data).length !== 1 ||
      data.kind !== 'SCT_SIMULATE_WAKEUP') return;
  event.ports[0].postMessage({kind: 'SCT_WAKEUP_SIMULATED'});
});
