// Relay bildirim service worker'ı. Yalnız push gösterir ve tıklanınca uygulamayı ilgili projede açar.
// Önbellek/çevrimdışı işi yok: catch-up uygulamanın kendi cursor'ıyla yapılır (§08).
self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (_) {}
  const title = data.title || 'Relay';
  event.waitUntil(self.registration.showNotification(title, {
    body: data.body || '',
    tag: data.tag || 'relay',          // aynı projenin bildirimleri tek satırda birleşir
    renotify: false,
    icon: 'icons/Icon-192.png',
    badge: 'icons/Icon-192.png',
    data: { url: data.url || './' },
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  // Yalnız kendi kökenimize git; bildirim içeriği başka adrese yönlendiremez.
  const target = new URL(event.notification.data && event.notification.data.url || './', self.registration.scope);
  if (target.origin !== self.location.origin) return;
  event.waitUntil((async () => {
    const all = await clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) {
      if (new URL(c.url).origin === target.origin && 'navigate' in c) {
        await c.navigate(target.href);
        return c.focus();
      }
    }
    return clients.openWindow(target.href);
  })());
});
