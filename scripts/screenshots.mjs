// The two pictures scripts/screenshots.sh cannot take of the window itself: a
// drag halfway through, and the page as an iPad has it. Run by that script.
import { createRequire } from 'module';
const { webkit, devices } = createRequire(process.env.CADENCE_PW + '/x.js')('playwright');
const base = process.env.CADENCE_WEB_URL, out = process.env.CADENCE_OUT;
const call = (action, args) => fetch(base + '/api/call', {
  method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action, args }),
});

const browser = await webkit.launch();
// The offer to connect a calendar is for somebody using it, not a picture.
const tidy = (page) => page.addStyleTag({ content: '.cal-banner { display: none !important; }' });

// A page has no edge of its own, and on a white README it bleeds into it.
const frame = async (png, name, radius) => {
  const page = await browser.newPage({ viewport: { width: 1400, height: 1000 }, deviceScaleFactor: 2 });
  await page.setContent(`<body style="margin:0;background:transparent"><div style="display:inline-block;padding:1px">
    <img style="display:block;zoom:0.5;border-radius:${radius * 2}px;box-shadow:0 0 0 2px rgba(128,128,128,.35)" src="data:image/png;base64,${png.toString('base64')}"></div>`);
  await page.waitForFunction(() => document.images[0].complete);
  await page.locator('div').screenshot({ path: `${out}/${name}`, omitBackground: true });
  await page.close();
};

// A task on its way to the calendar, with the place it would land.
await call('calendar', { scale: 'week' });
await call('setHours', { value: true });
const mac = await browser.newPage({ viewport: { width: 1200, height: 760 }, deviceScaleFactor: 2 });
await mac.goto(base);
await mac.waitForSelector('.row[data-id]');
await tidy(mac);
await mac.waitForTimeout(600);
const row = await mac.locator('.row[data-id]', { hasText: 'Fix the kitchen tap' }).boundingBox();
const noon = await mac.locator('.entry.block', { hasText: 'Test on older phones' }).boundingBox();
await mac.mouse.move(row.x + 90, row.y + row.height / 2);
await mac.mouse.down();
await mac.mouse.move(row.x + 140, row.y + row.height / 2 + 10, { steps: 4 });
await mac.mouse.move(noon.x + noon.width / 2, noon.y + noon.height + 24, { steps: 14 });
await mac.waitForTimeout(400);
const drag = await mac.screenshot({ clip: { x: 216, y: 0, width: 984, height: 620 } });
await mac.keyboard.press('Escape');
await mac.mouse.up();
await mac.close();
await frame(drag, 'drag.png', 12);

// The iPad: the same page, a task open.
const pad = await browser.newContext({ ...devices['iPad Pro 11 landscape'] });
await pad.addInitScript(() => Object.defineProperty(navigator, 'standalone', { get: () => true }));
const page = await pad.newPage();
await call('setLayout', { value: 'list' });
await page.goto(base);
await page.waitForSelector('.row[data-id]');
const id = await page.evaluate(() => [...document.querySelectorAll('.row[data-id]')]
  .find((r) => r.textContent.includes('Get the homepage ready')).dataset.id);
await call('select', { ids: [id] });
await call('inspect', { id });
await page.waitForSelector('.detail-open .detail-title');
await page.waitForTimeout(800);
await frame(await page.screenshot(), 'ipad.png', 18);
await pad.close();

// The phone: a list, a month with today's tasks under it, and a task.
await call('inspect', {});
await call('select', { ids: [] });
const pocket = await browser.newContext({
  viewport: { width: 393, height: 800 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true,
});
await pocket.addInitScript(() => Object.defineProperty(navigator, 'standalone', { get: () => true }));
const phone = await pocket.newPage();
const shoot = async (name) => { await phone.waitForTimeout(800); await frame(await phone.screenshot(), name, 36); };
await phone.goto(base);
await phone.waitForSelector('.row[data-id]');
await tidy(phone);
await shoot('iphone-list.png');
await call('setLayout', { value: 'calendar' });
await call('calendar', { scale: 'month' });
await phone.waitForSelector('.month.small .marks i');
await shoot('iphone-month.png');
await call('setLayout', { value: 'list' });
await call('inspect', { id });
await phone.waitForSelector('.detail-open .detail-title');
await shoot('iphone-task.png');
await browser.close();
