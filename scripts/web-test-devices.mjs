// What another device is and is not let do, checked from this Mac.
//
//   scripts/web-test.sh devices
//
// The scratch copy is opened to the network for the length of the run and
// put back as it was. "Another device" is a second browser that reaches this
// Mac by one of its own addresses rather than by 127.0.0.1 — which is the
// whole difference as far as the app can tell: it has no cookie and did not
// arrive over loopback.
//
// A finger is the one thing here that is not real. The touches are pointer
// events made up in the page, so what is checked is what the page does with
// a held, moved or lifted finger — not whether Safari on an iPad lets the
// page have them. That part needs the iPad.

import { createRequire } from 'node:module';

const require = createRequire((process.env.CADENCE_PW || process.cwd()) + '/');
const { webkit, devices } = require('playwright');

const local = process.env.CADENCE_WEB_URL || 'http://127.0.0.1:8791';
const port = new URL(local).port;
const results = [];
let failed = 0;

const get = async (url, options) => fetch(url, { redirect: 'manual', ...options });
const debug = async (path, body) => (await fetch(local + '/debug/' + path, body === undefined ? {} : { method: 'POST', body: String(body) })).json();
const state = async () => (await fetch(local + '/api/state')).json();
const call = async (action, args = {}) => (await fetch(local + '/api/call', {
  method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action, args }),
})).json();
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function ok(condition, what) { if (!condition) throw new Error(what); }
function expect(actual, wanted, what) {
  if (JSON.stringify(actual) !== JSON.stringify(wanted)) throw new Error(`${what}: got ${JSON.stringify(actual)}, wanted ${JSON.stringify(wanted)}`);
}
async function until(test, what, tries = 60) {
  for (let i = 0; i < tries; i += 1) {
    const value = await test();
    if (value) return value;
    await pause(50);
  }
  throw new Error(`never happened: ${what}`);
}
async function check(name, body) {
  try { await body(); results.push(`  ok    ${name}`); }
  catch (error) { failed += 1; results.push(`  FAIL  ${name}\n          ${String(error.message || error).split('\n')[0]}`); }
}

const was = await debug('sharing');
const browser = await webkit.launch();
let away = '';
let context;
let page;
let mine;

// A finger, made of the events a finger makes.
const touch = (type, x, y) => page.evaluate(({ type, x, y }) => {
  const under = document.elementFromPoint(x, y) || document.body;
  under.dispatchEvent(new PointerEvent(type, {
    bubbles: true, cancelable: true, pointerId: 7, pointerType: 'touch', isPrimary: true,
    clientX: x, clientY: y, button: 0, buttons: type === 'pointerup' ? 0 : 1,
  }));
}, { type, x, y });
const centre = async (selector) => {
  const b = await page.locator(selector).first().boundingBox();
  if (!b) throw new Error(`nothing on screen matches ${selector}`);
  return { x: b.x + b.width / 2, y: b.y + b.height / 2 };
};
const drawn = (version) => page.waitForFunction((v) => window.C && C.state && C.state.version >= v, version, { timeout: 4000 });

try {
  await check('switched to this Mac only, the port is not there for anything else', async () => {
    await debug('access', 'thisMac');
    await until(async () => (await debug('sharing')).access === 'thisMac', 'the setting');
    for (const host of was.addresses) {
      // This Mac's own name can come round by loopback, where something is
      // listening — and says no, because the name is not a loopback one.
      const reached = await get(`http://${host}:${port}/pair`, { signal: AbortSignal.timeout(1500) }).then((r) => r.status !== 403, () => false);
      ok(!reached, `${host} answered`);
    }
    expect((await get(local + '/api/version')).status, 200, 'this Mac itself');
  });

  await debug('access', 'network');
  await until(async () => (await debug('sharing').catch(() => ({}))).access === 'network', 'the setting');
  for (const host of (await debug('sharing')).addresses) {
    const reached = await get(`http://${host}:${port}/pair`, { signal: AbortSignal.timeout(1500) }).then((r) => r.status === 200, () => false);
    if (reached && !away) away = `http://${host}:${port}`;
    if (!reached) { failed += 1; results.push(`  FAIL  ${host} does not answer once the network is allowed`); }
  }
  if (!away) throw new Error('This Mac has no address but 127.0.0.1 to be reached at.');

  await check('a device that has not been added is shown the door and nothing else', async () => {
    const index = await get(away + '/');
    expect([index.status, index.headers.get('location')], [303, '/pair'], 'the front page');
    expect((await get(away + '/api/state')).status, 401, 'the tasks');
    expect((await get(away + '/app.css')).status, 401, 'the stylesheet');
    expect((await get(away + '/api/call', { method: 'POST', body: '{"action":"undo"}' })).status, 401, 'an action');
    expect((await get(away + '/debug/window')).status, 401, 'a debug route');
    expect((await get(away + '/debug/pair', { method: 'POST', body: '10' })).status, 401, 'asking for a code from outside');
    expect((await get(away + '/api/state', { headers: { Cookie: 'cadence_device=made-up' } })).status, 401, 'a cookie nobody issued');
  });

  await check('a request made from another site is refused, even from this Mac', async () => {
    const reply = await get(local + '/api/call', { method: 'POST', headers: { Origin: 'http://elsewhere.example' }, body: '{"action":"undo"}' });
    expect(reply.status, 403, 'a cross-site action');
  });

  await check('six digits get five guesses, and the link outlives them', async () => {
    const offered = await debug('pair', 10);
    ok(/^\d{6}$/.test(offered.digits), 'no digits were offered');
    const wrong = offered.digits === '000000' ? '111111' : '000000';
    const guess = (code) => get(away + '/pair', { method: 'POST', body: JSON.stringify({ code }) });
    for (let i = 0; i < 5; i += 1) expect((await guess(wrong)).status, 403, `wrong guess ${i + 1}`);
    expect((await guess(offered.digits)).status, 403, 'the right digits after five wrong ones');
    ok((await debug('sharing')).offering, 'a stranger’s guesses took the link away too');
  });

  await check('a link adds the device once, by a button, and never asks again', async () => {
    const before = (await debug('sharing')).devices.map((d) => d.id);
    const offered = await debug('pair', 10);
    const link = `${away}/pair#${offered.secret}`;

    context = await browser.newContext({ ...devices['iPad Pro 11 landscape'] });
    page = await context.newPage();
    await page.goto(away + '/');
    ok(page.url().endsWith('/pair'), `an unknown device landed on ${page.url()}`);
    await page.goto(link);
    // Merely opening the link has spent nothing.
    await pause(200);
    ok((await debug('sharing')).offering, 'opening the link used the code up');
    await page.click('#go');
    await page.waitForSelector('.row[data-id]', { timeout: 5000 });

    const now = (await debug('sharing')).devices;
    mine = now.find((d) => !before.includes(d.id));
    ok(mine, 'no device was added to the list');
    expect(mine.name, 'iPad · Safari', 'what the Mac calls it');
    const cookie = (await context.cookies()).find((c) => c.name === 'cadence_device');
    ok(cookie && cookie.httpOnly && cookie.sameSite === 'Strict', 'the cookie can be read by scripts or sent from other sites');
    ok(cookie.expires - Date.now() / 1000 > 300 * 86400, 'the cookie does not last');

    // The same link again, from something else.
    const other = await browser.newContext();
    const second = await other.newPage();
    await second.goto(link);
    await second.click('#go');
    await second.waitForFunction(() => document.getElementById('problem').textContent.length > 0);
    expect((await debug('sharing')).devices.length, now.length, 'devices after the link was used twice');
    await other.close();

    await page.reload();
    await page.waitForSelector('.row[data-id]');
  });

  await check('the device\'s Home Screen icon gets in by itself, once', async () => {
    // What "Add to Home Screen" reads: the manifest the page offers.
    await page.waitForSelector('link[rel="manifest"]', { state: 'attached', timeout: 4000 });
    const href = await page.evaluate(() => document.querySelector('link[rel="manifest"]').href);
    const manifest = await (await get(href)).json();
    ok(/^\/pair#.{20,}/.test(manifest.start_url), `the icon would open ${manifest.start_url}`);
    expect(manifest.display, 'standalone', 'how the icon opens');
    // Asked for without the code, it gives nothing away.
    expect((await (await get(away + '/manifest.webmanifest?h=made-up')).json()).start_url, '/', 'a manifest for a stranger');

    // The icon: its own cookies, none of them, and it says it is standalone.
    const before = (await debug('sharing')).devices;
    const icon = await browser.newContext({ ...devices['iPad Pro 11 landscape'] });
    await icon.addInitScript(() => Object.defineProperty(navigator, 'standalone', { get: () => true }));
    const opened = await icon.newPage();
    await opened.goto(away + manifest.start_url);
    await opened.waitForSelector('.row[data-id]', { timeout: 6000 });
    const now = (await debug('sharing')).devices;
    const added = now.find((d) => !before.some((b) => b.id === d.id));
    ok(added, 'the icon was not added to the list');
    expect(added.name, 'iPad · Home Screen', 'what the Mac calls it');
    ok(!(await opened.evaluate(() => document.querySelector('link[rel="manifest"]'))), 'an icon offered to make another icon');

    // iPadOS blurs the top of the page into its status bar, header and all,
    // unless what it finds there passes WebKit's test for a fixed bar. This is
    // that test's conditions; only an iPad can say what it then does.
    const edge = () => {
      const at = document.elementsFromPoint(innerWidth / 2, 4)[0];
      const box = at.getBoundingClientRect(), style = getComputedStyle(at);
      const buttons = [...document.querySelectorAll('.pane-head button, .sb-head button')].filter((b) => b.offsetWidth);
      return {
        id: at.id, position: style.position, wide: box.width / innerWidth, height: box.height, colour: style.backgroundColor,
        covered: buttons.filter((b) => { const r = b.getBoundingClientRect(); return r.width && r.top < box.bottom && r.bottom > box.top; }).length,
        buttons: buttons.length,
      };
    };
    const top = await opened.evaluate(edge);
    expect(top.id, 'top-edge', 'what is at the top of the page');
    expect(top.position, 'fixed', 'how it is placed');
    ok(top.wide >= 0.9, `it is ${top.wide} of the width`);
    ok(top.height > 10 && top.height < 100, `it is ${top.height} tall`);
    ok(/^rgb\(/.test(top.colour), `its colour is ${top.colour}`);
    ok(top.buttons > 2, 'no header buttons were found');
    expect(top.covered, 0, 'header buttons under it');
    // A tab has bars of its own and needs none of this.
    ok((await page.evaluate(edge)).id !== 'top-edge', 'the strip is there in a browser tab too');

    // Every later launch opens the same address, with the cookie it now has.
    await opened.goto(away + manifest.start_url);
    await opened.waitForSelector('.row[data-id]', { timeout: 6000 });
    expect((await debug('sharing')).devices.length, now.length, 'devices after opening the icon again');

    // And the same address from anything else is back to asking for digits.
    const stranger = await browser.newContext({ ...devices['iPad Pro 11 landscape'] });
    await stranger.addInitScript(() => Object.defineProperty(navigator, 'standalone', { get: () => true }));
    const third = await stranger.newPage();
    await third.goto(away + manifest.start_url);
    await third.waitForSelector('#digits:not([hidden])', { timeout: 6000 });
    expect((await debug('sharing')).devices.length, now.length, 'devices after a spent code was presented');
    await stranger.close();
    await icon.close();
    await debug('forget', added.id);
  });

  await check('what the Mac changes is on the device at once', async () => {
    const before = await state();
    const row = before.sections.flatMap((s) => s.items)[0];
    await call('select', { ids: [row.id] });
    const started = Date.now();
    await page.waitForFunction((id) => C.state.selection.includes(id), row.id, { timeout: 2000 });
    ok(Date.now() - started < 1000, `it took ${Date.now() - started} ms`);
    await call('select', { ids: [] });
  });

  await check('the device arranges itself, and the Mac\'s window is left as it was', async () => {
    const before = (await state()).ui;
    const other = before.layout === 'calendar' ? 'list' : 'calendar';
    await page.click(`[data-action="set-layout"][data-layout="${other}"]`);
    await page.waitForFunction((layout) => C.ui.layout === layout, other);
    await pause(400);
    expect((await state()).ui.layout, before.layout, 'the window\'s layout');
    await page.reload();
    await page.waitForFunction((layout) => window.C && C.state && C.ui.layout === layout, other);
    await page.click('[data-action="set-layout"][data-layout="split"]');
    await page.waitForFunction(() => C.ui.layout === 'split');
  });

  await check('a tap opens the task; a finger that moves at once was scrolling', async () => {
    const before = await state();
    const row = before.sections.flatMap((s) => s.items).find((item) => !item.block);
    const at = await centre(`.row[data-id="${row.id}"]`);

    await touch('pointerdown', at.x, at.y);
    await touch('pointermove', at.x, at.y + 30);
    await touch('pointermove', at.x, at.y + 60);
    await touch('pointerup', at.x, at.y + 60);
    await pause(450);
    const scrolled = await state();
    expect([scrolled.selection, scrolled.detail && scrolled.detail.id], [before.selection, before.detail && before.detail.id], 'after a scroll');
    ok(!(await page.evaluate(() => C.dragging)), 'a scroll picked the row up');

    await touch('pointerdown', at.x, at.y);
    await touch('pointerup', at.x, at.y);
    await until(async () => { const s = await state(); return s.detail && s.detail.id === row.id; }, 'the panel for the tapped task');
    await call('inspect', {});
    await call('select', { ids: [] });
  });

  await check('a finger held on a task picks it up, and it lands where it is let go', async () => {
    const before = await state();
    const row = before.sections.flatMap((s) => s.items).find((item) => !item.block && !item.done);
    await call('calendar', { scale: 'week' });
    await page.evaluate(() => { if (!C.ui.hours) C.actions['cal-hours'](); });
    await page.waitForSelector('.cal-cols');
    await pause(150);
    const from = await centre(`.row[data-id="${row.id}"]`);
    const to = await page.evaluate(() => {
      const g = C.grid();
      g.scroll.scrollTop = Math.max(0, 15 * g.hh - g.scroll.clientHeight / 2);
      const fresh = C.grid();
      return { x: fresh.rect.left + (fresh.days.length - 0.5) * fresh.colWidth, y: fresh.rect.top + 15 * fresh.hh, day: fresh.days[fresh.days.length - 1] };
    });

    await touch('pointerdown', from.x, from.y);
    await pause(120);
    ok(!(await page.evaluate(() => C.dragging)), 'picked up before the wait was over');
    await pause(320);
    ok(await page.evaluate(() => C.dragging && C.dragging.kind === 'task'), 'holding still did not pick it up');
    for (let i = 1; i <= 8; i += 1) await touch('pointermove', from.x + (to.x - from.x) * i / 8, from.y + (to.y - from.y) * i / 8);
    ok(await page.evaluate(() => !!document.querySelector('.cal-overlay .ghost')), 'no landing block under the finger');
    await touch('pointerup', to.x, to.y);

    const placed = await until(async () => {
      const found = (await state()).calendar.entries.find((item) => item.kind === 'block' && item.taskID === row.id);
      return found || null;
    }, 'the block');
    const start = new Date(placed.start);
    expect([start.getHours(), start.getMinutes()], [15, 0], 'the time it was filed at');
    ok(!(await state()).detail, 'letting go opened the panel');
    await call('undo');
    await until(async () => !(await state()).calendar.entries.some((item) => item.taskID === row.id && item.kind === 'block'), 'undo');
    await call('select', { ids: [] });
  });

  await check('removed from the list, the device is back at the door', async () => {
    await debug('forget', mine.id);
    await page.waitForURL(/\/pair$/, { timeout: 30000 });
    expect((await context.request.get(away + '/api/state')).status(), 401, 'the tasks, with the old cookie');
    mine = null;
  });
} finally {
  if (mine) await debug('forget', mine.id).catch(() => {});
  for (const device of (await debug('sharing')).devices) {
    if (!was.devices.some((d) => d.id === device.id)) await debug('forget', device.id);
  }
  await debug('access', was.access).catch(() => {});
  await browser.close();
}

console.log(results.join('\n'));
console.log(failed ? `\n${failed} failed` : `\nall ${results.length} passed`);
process.exit(failed ? 1 : 0);
