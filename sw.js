// Service worker Mercy Cares : affiche les notifications envoyées par la boutique,
// même lorsque le site est fermé, et ouvre la bonne page au clic.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));

self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { title: 'Mercy Cares', body: event.data ? event.data.text() : '' }; }
  const scope = self.registration.scope;
  // Seules les adresses du site lui-même sont ouvertes au clic.
  const url = typeof data.url === 'string' && data.url.startsWith(scope) ? data.url : scope + '#compte-notifications';
  event.waitUntil(self.registration.showNotification(String(data.title || 'Mercy Cares').slice(0, 120), {
    body: String(data.body || '').slice(0, 300),
    icon: scope + 'img/icon-192.png',
    badge: scope + 'img/icon-badge.png',
    tag: data.tag || undefined,
    data: { url },
    lang: 'fr'
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const url = event.notification.data && event.notification.data.url || self.registration.scope;
  event.waitUntil((async () => {
    const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const w of wins) {
      if (w.url.startsWith(self.registration.scope)) { await w.focus(); return w.navigate(url); }
    }
    return self.clients.openWindow(url);
  })());
});
