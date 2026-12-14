// Retirement endpoint for existing registrations only. New pages never register
// a worker. Leave requests alone and let pre-update tabs finish their work.
const BUILD_VERSION = '__MUSHAVO_BUILD_VERSION__';

// Tabs running the old refresh button verify the waiting build before reloading.
// Only their explicit refresh request may activate this worker ahead of time.
self.addEventListener('message', event => {
  const { type, version } = event.data || {};
  const port = event.ports[0];
  if (type === 'MUSHAVO_PWA_STATUS') {
    port?.postMessage({ ok: true, manualUpdates: false, buildVersion: BUILD_VERSION });
  } else if (type === 'MUSHAVO_ACTIVATE_UPDATE' && version === BUILD_VERSION) {
    event.waitUntil(self.skipWaiting());
    port?.postMessage({ ok: true, buildVersion: BUILD_VERSION });
  }
});

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    try {
      const keys = await caches.keys();
      await Promise.all(keys.filter(key => key.startsWith('mushavo-pwa-shell-')).map(key => caches.delete(key)));
    } finally {
      await self.registration.unregister();
    }
  })());
});
