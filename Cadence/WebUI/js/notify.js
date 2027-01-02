// Notifications on this device, which a server sends (`PushAccess`).
//
// Each device says for itself, and none is asked: a phone and a Mac on one desk
// would otherwise both speak up about everything.

(function () {
  // null where there is nothing to offer: the app's own window, a page from a
  // Mac, which has no HTTPS, a browser that cannot.
  // 'icon' is an iPhone's or iPad's, which can from the Home Screen and only there.
  let state = null;
  let key = null;
  let busy = false;

  const can = 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const isApple = /iPhone|iPad/.test(navigator.userAgent) || (/Mac/.test(navigator.platform) && navigator.maxTouchPoints > 1);

  async function ask(path, body) {
    const response = await fetch(path, body === undefined ? {} : {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    });
    if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || 'Cadence could not do that.');
    return response.json();
  }

  const bytes = (text) => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
  const told = (subscription, hello) => {
    const { endpoint, keys } = subscription.toJSON();
    return ask('/api/push', { endpoint, key: keys.p256dh, secret: keys.auth, hello });
  };
  function become(next) { state = next; C.invalidate(); }

  async function begin() {
    if (C.inApp) return;
    let offered;
    try { offered = await ask('/api/push'); } catch (_) { return; }
    if (!offered.key) return;
    key = offered.key;
    if (!can) { if (isApple && !C.standalone) become('icon'); return; }
    // Before it is wanted: iOS asks the person only while it is answering a
    // press, and this could take longer than it waits.
    const registration = await navigator.serviceWorker.register('/sw.js');
    navigator.serviceWorker.addEventListener('message', (event) => {
      if (event.data && event.data.task) C.call('inspect', { id: event.data.task });
    });
    const subscription = await registration.pushManager.getSubscription();
    if (Notification.permission === 'denied') return become('blocked');
    if (!subscription || !offered.endpoint) return become('off');
    // A browser changes the address now and then, and tells nobody.
    if (subscription.endpoint !== offered.endpoint) await told(subscription, false);
    become('on');
  }

  async function turnOn() {
    const answer = await Notification.requestPermission();
    if (answer !== 'granted') { become(answer === 'denied' ? 'blocked' : 'off'); return; }
    const registration = await navigator.serviceWorker.ready;
    // One made for another key, by a server that has been set up again.
    const old = await registration.pushManager.getSubscription();
    if (old) await old.unsubscribe();
    const subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: bytes(key) });
    await told(subscription, true);
    // The one that arrives now says what to expect.
    become('on');
  }

  async function turnOff() {
    await ask('/api/push/off', {});
    become('off');
    const registration = await navigator.serviceWorker.ready;
    const subscription = await registration.pushManager.getSubscription();
    if (subscription) await subscription.unsubscribe();
  }

  C.notifications = () => state;

  C.actions.notifications = async () => {
    if (state === 'icon') return C.toast('Add Cadence to the Home Screen and open it from there. iOS only lets it send notifications that way.');
    if (state === 'blocked') return C.toast('This device is not letting Cadence send notifications. Allow them in its settings, then open Cadence again.');
    if (busy || !state) return;
    busy = true;
    try { await (state === 'on' ? turnOff() : turnOn()); }
    catch (error) { C.toast('Notifications could not be changed. ' + ((error && error.message) || '')); }
    finally { busy = false; }
  };

  C.renderNotifications = function () {
    if (!state) return '';
    const on = state === 'on';
    return `<div class="sb-group" data-key="device"><div class="sb-title">THIS DEVICE</div>`
      + `<div class="sb-item" data-key="notifications" data-action="notifications" role="switch" aria-checked="${on}" aria-label="Notifications">`
      + `<span class="glyph">${C.icon('bell', 15)}</span><span class="name">Notifications</span>`
      + `<span class="count">${on ? 'On' : 'Off'}</span></div></div>`;
  };

  begin().catch(() => {});
})();
