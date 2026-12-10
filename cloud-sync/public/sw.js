self.addEventListener("push", event => {
  const message = event.data?.json();
  if (!message?.title) return;
  event.waitUntil(self.registration.showNotification(message.title, {
    body: message.body,
    tag: message.tag,
    icon: "/icon-192.png",
  }));
});

self.addEventListener("notificationclick", event => {
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await clients.matchAll({ type: "window", includeUncontrolled: true });
    const home = windows.find(window => new URL(window.url).pathname === "/");
    if (home) await home.focus();
    else await clients.openWindow("/");
  })());
});
