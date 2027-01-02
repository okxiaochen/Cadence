// Shows what the server sends while the page is closed. Nothing else: there is
// no copy of anything kept here, and the page still needs a connection.

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

// Something has to be shown each time. A browser that is sent one and shows
// nothing stops being sent them.
self.addEventListener('push', (event) => {
  let message = {};
  try { message = event.data.json(); } catch (_) { /* it says it is from Cadence, then */ }
  event.waitUntil(self.registration.showNotification(message.title || 'Cadence', {
    body: message.body || '',
    tag: message.tag,
    icon: '/icon.png',
    data: { task: message.task || null },
  }));
});

// To the task, in the page that is open if there is one.
self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const { task } = event.notification.data || {};
  event.waitUntil((async () => {
    const open = (await self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
      .find((client) => new URL(client.url).pathname === '/');
    if (!open) return self.clients.openWindow(task ? '/?task=' + encodeURIComponent(task) : '/');
    if (task) open.postMessage({ task });
    return open.focus();
  })());
});
