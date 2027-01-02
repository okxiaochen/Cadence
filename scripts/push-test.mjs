// See scripts/push-test.sh.
import { execFileSync } from 'node:child_process';
import { createDecipheriv, createECDH, createPublicKey, hkdfSync, randomBytes, verify } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import net from 'node:net';
import tls from 'node:tls';
import vm from 'node:vm';

const { webkit, chromium, devices } = createRequire(process.env.CADENCE_PW + '/')('playwright');
const name = process.argv[2], base = 'https://localhost:8802', service = 'http://host.docker.internal:8803';

let failed = 0;
const check = (what, ok, seen = '') => {
  console.log(`  ${ok ? 'ok   ' : 'FAIL '} ${what}${ok ? '' : '   ' + JSON.stringify(seen)}`);
  if (!ok) failed += 1;
};
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const until = async (test, ms) => { for (const end = Date.now() + ms; Date.now() < end; await wait(100)) if (await test()) return true; return false; };
const cadence = (...words) => execFileSync('docker', ['exec', name, 'cadence', ...words], { encoding: 'utf8' });
const two = (n) => String(n).padStart(2, '0');

// What Fly does: HTTPS outside, plain inside.
tls.createServer({
  key: readFileSync(process.env.CADENCE_TLS + '/key.pem'), cert: readFileSync(process.env.CADENCE_TLS + '/cert.pem'),
}, (outside) => {
  const inside = net.connect(8801, '127.0.0.1');
  outside.pipe(inside).pipe(outside);
  outside.on('error', () => inside.destroy());
  inside.on('error', () => outside.destroy());
}).listen(8802, 'localhost');
await until(async () => { try { return (await fetch(base + '/pair')).ok; } catch (_) { return false; } }, 15000);

// ---- Apple, and the phone that opens what it passes on ----

const own = createECDH('prime256v1');
own.generateKeys();
const secret = randomBytes(16), got = [];
let answer = 201;
http.createServer((request, response) => {
  const parts = [];
  request.on('data', (part) => parts.push(part)).on('end', () => {
    got.push({ at: new Date(), path: request.url, headers: request.headers, body: Buffer.concat(parts) });
    response.writeHead(answer).end();
  });
}).listen(8803);

function open(body) {
  const salt = body.subarray(0, 16), theirs = body.subarray(21, 86), sealed = body.subarray(86);
  const key = Buffer.from(hkdfSync('sha256', own.computeSecret(theirs), secret, Buffer.concat([Buffer.from('WebPush: info\0'), own.getPublicKey(), theirs]), 32));
  const derive = (what, count) => Buffer.from(hkdfSync('sha256', key, salt, `Content-Encoding: ${what}\0`, count));
  const box = createDecipheriv('aes-128-gcm', derive('aes128gcm', 16), derive('nonce', 12));
  box.setAuthTag(sealed.subarray(-16));
  const text = Buffer.concat([box.update(sealed.subarray(0, -16)), box.final()]);
  return JSON.parse(text.subarray(0, text.lastIndexOf(2)).toString());
}

// ---- The phone ----

// No browser a script can drive is given an address by Apple, so what iOS
// answers with is put in here. Everything else on the page is the page's.
const asIOS = ({ endpoint, p256dh, auth }) => {
  let subscription = null;
  window.asked = { permission: 0, key: null };
  const manager = {
    getSubscription: async () => subscription,
    subscribe: async ({ applicationServerKey }) => {
      window.asked.key = Array.from(applicationServerKey);
      subscription = { endpoint, toJSON: () => ({ endpoint, keys: { p256dh, auth } }), unsubscribe: async () => { subscription = null; return true; } };
      return subscription;
    },
  };
  const registration = { pushManager: manager };
  Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: {
    register: async (path) => { window.asked.worker = path; return registration; }, ready: Promise.resolve(registration), addEventListener() {},
  } });
  window.PushManager = function PushManager() {};
  window.Notification = { permission: 'default', requestPermission: async () => { window.asked.permission += 1; window.Notification.permission = 'granted'; return 'granted'; } };
};

const browser = await webkit.launch();
async function phone(script) {
  const context = await browser.newContext({ ...devices['iPhone 15'], ignoreHTTPSErrors: true });
  if (script) await context.addInitScript(script, { endpoint: service + '/phone', p256dh: own.getPublicKey('base64url'), auth: secret.toString('base64url') });
  const page = await context.newPage();
  await page.goto(base + '/pair');
  await page.fill('#digits', JSON.parse(cadence('device', 'add', '--json')).digits);
  await page.click('#go');
  await page.waitForURL(base + '/');
  await page.waitForSelector('.list-scroll, .list');
  return page;
}
const item = '[data-action="notifications"]';
async function openSidebar(page) {
  if (!await page.evaluate(() => C.ui.sidebarOver)) await page.evaluate(() => C.actions['toggle-sidebar']());
  await page.waitForSelector(item);
  await page.waitForTimeout(350);
}

const tab = await phone(({}) => { delete window.PushManager; });
await openSidebar(tab);
await tab.click(item);
check('in a tab on an iPhone it says to use the Home Screen', /Home Screen/.test(await tab.textContent('#toast')), await tab.textContent('#toast'));
await tab.context().close();

const page = await phone(asIOS);
await openSidebar(page);
check('nobody is asked until they press', await page.evaluate(() => window.asked.permission) === 0);
check('and it is off to begin with', /Off/.test(await page.textContent(item)), await page.textContent(item));
await page.click(item);
check('the phone is sent one there and then', await until(() => got.length === 1, 8000), got.length);
check('which it can read', open(got[0].body).title === 'Notifications are on', got[0] && open(got[0].body));
check('and the page says it is on', await until(async () => /On/.test(await page.textContent(item)), 3000));
await page.screenshot({ path: process.env.CADENCE_SHOTS + '/push-on.png' });

const [, token, key] = got[0].headers.authorization.match(/^vapid t=(.+), k=(.+)$/);
const point = Buffer.from(key, 'base64url'), [head, claims, signature] = token.split('.');
check('signed by the key the browser was given', Buffer.from(await page.evaluate(() => window.asked.key)).equals(point) && verify(
  'sha256', Buffer.from(`${head}.${claims}`),
  { key: createPublicKey({ format: 'jwk', key: { kty: 'EC', crv: 'P-256', x: point.subarray(1, 33).toString('base64url'), y: point.subarray(33).toString('base64url') } }), dsaEncoding: 'ieee-p1363' },
  Buffer.from(signature, 'base64url'),
));

// ---- A task that comes due ----

// The next whole minute that is at least twenty seconds off.
const start = new Date(Math.ceil((Date.now() + 20000) / 60000) * 60000);
const later = new Date(start.getTime() + 300000);
const clock = (d) => [`${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`, `${two(d.getHours())}:${two(d.getMinutes())}`].join(' ');
for (const [title, when] of [['给牙医打电话', start], ['Call the bank', later]]) {
  cadence('task', 'add', title, '--at', clock(when), '--estimate', '30');
}
// ---- What the phone does with it, and where a press goes ----

const sent = { title: '给牙医打电话', body: 'Now until 3:00 PM', task: '', tag: 'start-x' };
const chrome = await chromium.launch({ channel: 'chromium', args: ['--ignore-certificate-errors'] });
{
  const context = await chrome.newContext({ ignoreHTTPSErrors: true });
  const desk = await context.newPage();
  await desk.goto(base + '/pair');
  await desk.fill('#digits', JSON.parse(cadence('device', 'add', '--json')).digits);
  await desk.click('#go');
  await desk.waitForURL(base + '/');
  await until(async () => (sent.task = await desk.evaluate((title) => C.state?.sections.flatMap((s) => s.items).find((t) => t.title === title)?.id || '', sent.title)), 5000);
  check('the task is on the page', sent.task.length === 36, sent.task);
  await context.grantPermissions(['notifications'], { origin: base });
  const registered = await until(() => desk.evaluate(async () => !!(await navigator.serviceWorker.getRegistration())?.active), 5000);
  check('the worker loads, in a browser that has them', registered);
  const session = await context.newCDPSession(desk);
  const registrations = [];
  session.on('ServiceWorker.workerRegistrationUpdated', (event) => registrations.push(...event.registrations));
  await session.send('ServiceWorker.enable');
  await until(() => registrations.length > 0, 3000);
  await session.send('ServiceWorker.deliverPushMessage', { origin: base, registrationId: registrations[0]?.registrationId, data: JSON.stringify(sent) });
  let shown = [];
  await until(async () => (shown = await desk.evaluate(async () => (await (await navigator.serviceWorker.ready).getNotifications()).map((n) => ({ title: n.title, body: n.body, data: n.data })))).length, 5000);
  check('and shows what it was sent', shown.length === 1 && shown[0].title === sent.title && shown[0].body === sent.body && shown[0].data.task === sent.task, shown);

  // A press on a notification cannot be made from here, so the worker is asked
  // what it would do about one.
  const press = async (clients) => {
    const handlers = {}, did = [];
    const all = clients.map((url) => ({ url, postMessage: (m) => did.push(['tell', m.task]), focus: async () => did.push(['focus']) }));
    vm.runInNewContext(readFileSync('Cadence/WebUI/sw.js', 'utf8'), { URL, self: {
      addEventListener: (what, handler) => { handlers[what] = handler; },
      clients: { matchAll: async () => all, openWindow: async (url) => did.push(['open', url]) },
    } });
    let work;
    handlers.notificationclick({ notification: { close() {}, data: { task: sent.task } }, waitUntil: (promise) => { work = promise; } });
    await work;
    return JSON.stringify(did);
  };
  check('a press goes to the page that is open', await press([base + '/']) === JSON.stringify([['tell', sent.task], ['focus']]));
  check('or opens one', await press([]) === JSON.stringify([['open', '/?task=' + sent.task]]));
  await desk.goto(base + '/?task=' + sent.task);
  check('on the task', await until(() => desk.evaluate((id) => !!C.state?.detail && C.state.detail.id === id, sent.task), 5000));
  await desk.evaluate(() => C.actions['detail-close']());
  await until(() => desk.evaluate(() => !C.state.detail), 3000);
  await desk.evaluate((id) => navigator.serviceWorker.dispatchEvent(new MessageEvent('message', { data: { task: id } })), sent.task);
  check('and when told while open', await until(() => desk.evaluate((id) => C.state.detail?.id === id, sent.task), 5000));
}
await chrome.close();

// ---- By now, or soon ----

check('two come at once: one starting, and one in five minutes', await until(() => got.length >= 3, start - Date.now() + 9000), got.length);
await wait(6000);
const said = got.slice(1).map((one) => ({ ...open(one.body), late: one.at - start, raw: one.body }));
check('each of them once', said.length === 2, said.map((one) => one.title));
const now = said.find((one) => one.title === '给牙医打电话'), next = said.find((one) => one.title === 'Up next: Call the bank');
check('with the task\'s name, Chinese and all', now && next, said.map((one) => one.title));
check('and its own id', now?.task === sent.task, now?.task);
check('on time', said.every((one) => one.late >= 0 && one.late < 8000), said.map((one) => one.late));
check('in this time zone\'s hours', now && now.body.startsWith('Now until ') && now.body.includes(`:${two((start.getMinutes() + 30) % 60)}`), now && now.body);
check('and nobody in between could read it', said.every((one) => !one.raw.includes('Call the bank') && !one.raw.includes('给牙医')));

// ---- And stopping ----

const held = () => JSON.parse(execFileSync('docker', ['exec', name, 'cat', '/data/devices.json'], { encoding: 'utf8' })).push.subscriptions.length;
await page.click(item);
check('off is off', await until(() => held() === 0, 3000) && /Off/.test(await page.textContent(item)));
await page.click(item);
await until(() => held() === 1, 5000);
answer = 410;
await page.click(item);
await until(() => held() === 0, 3000);
await page.click(item);
check('a phone that has gone is forgotten', await until(() => got.length >= 5 && held() === 0, 8000), held());

const bad = await page.evaluate(async () => (await fetch('/api/push', { method: 'POST', body: JSON.stringify({ endpoint: 'http://169.254.169.254/x', key: 'x', secret: 'x' }) })).status);
check('and it will not post to just anywhere', bad === 400, bad);

await browser.close();
console.log(failed ? `\n${failed} failed` : '\nAll passed');
process.exit(failed ? 1 : 0);
