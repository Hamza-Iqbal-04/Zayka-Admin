// web/firebase-messaging-sw.js
importScripts('https://www.gstatic.com/firebasejs/9.10.0/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/9.10.0/firebase-messaging-compat.js');

// Initialize from Firebase Hosting auto-config (/__/firebase/init.js) so one build
// works across every client project (chowking-qa, mddprod-2954f, etc.).
try {
    importScripts('/__/firebase/init.js');
} catch (_) {}

if (!firebase.apps.length) {
    firebase.initializeApp({
        apiKey: "AIzaSyBtS42vOJrBfLUxGF5viQ4GJLXBvwaf-hU",
        authDomain: "mddprod-2954f.firebaseapp.com",
        projectId: "mddprod-2954f",
        storageBucket: "mddprod-2954f.firebasestorage.app",
        messagingSenderId: "21940943998",
        appId: "1:21940943998:web:4c752c992d2ef5f4ffec2f",
        measurementId: "G-PC7F73PN6E"
    });
}

const messaging = firebase.messaging();

messaging.onBackgroundMessage((payload) => {
    console.log('[firebase-messaging-sw.js] Received background message ', payload);
    const data = payload.data || {};
    const notification = payload.notification || {};
    const orderId = data.orderId || data.order_id || '';
    const notificationTitle =
        notification.title || data.title || 'New order received';
    const body =
        notification.body || data.body || data.message || 'Open Zayka Admin to review it.';
    const notificationOptions = {
        body,
        icon: notification.icon || '/favicon.png',
        badge: '/icons/Icon-192.png',
        tag: orderId ? `order-${orderId}` : 'zayka-admin-order',
        renotify: true,
        requireInteraction: data.requireInteraction !== 'false',
        data: {
            ...data,
            url: data.clickUrl || data.link || '/'
        }
    };

    self.registration.showNotification(notificationTitle, notificationOptions);
});

self.addEventListener('notificationclick', (event) => {
    event.notification.close();
    const targetUrl = event.notification.data?.url || '/';
    event.waitUntil((async () => {
        const allClients = await clients.matchAll({
            type: 'window',
            includeUncontrolled: true
        });
        for (const client of allClients) {
            if ('focus' in client) {
                await client.focus();
                if ('navigate' in client) {
                    await client.navigate(targetUrl);
                }
                return;
            }
        }
        if (clients.openWindow) {
            await clients.openWindow(targetUrl);
        }
    })());
});
