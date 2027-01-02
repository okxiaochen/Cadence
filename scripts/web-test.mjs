// Drives the page-drawn interface the way a hand would, and checks what the
// database says afterwards.
//
//   scripts/web-dev.sh --reseed      a scratch copy of the app on made-up tasks
//   scripts/web-test.sh              this, against it
//
// It moves a real pointer in WebKit — the engine the app's window uses — and
// reads the result back from the app, not from the page. A drag that draws a
// convincing ghost and then files the block an hour off fails here.
//
// Every check undoes what it did, so the checks can run in any order and a
// second run starts from the same tasks as the first.

import { createRequire } from 'node:module';
import { mkdirSync } from 'node:fs';

const require = createRequire((process.env.CADENCE_PW || process.cwd()) + '/');
const { webkit } = require('playwright');

const base = process.env.CADENCE_WEB_URL || 'http://127.0.0.1:8791';
const shots = process.env.CADENCE_SHOTS || '';
// A server lets nobody in for being on the same machine: `name=value` of a
// device that has been added.
const cookie = process.env.CADENCE_WEB_COOKIE || '';
const headers = cookie ? { Cookie: cookie } : {};
const only = process.argv.slice(2);
if (shots) mkdirSync(shots, { recursive: true });

const MIN = 60000;
// Tall enough that the hours from nine to five are on screen under today's
// whole list: several drags go from one to another without scrolling between.
const WINDOW = { width: 1180, height: 960 };
const results = [];
let page;

// ---- Talking to the app ----------------------------------------------------

const state = async () => (await fetch(base + '/api/state', { headers })).json();
const call = async (action, args = {}) => {
  const reply = await (await fetch(base + '/api/call', {
    method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify({ action, args }),
  })).json();
  if (!reply.ok) throw new Error(`${action}: ${reply.error}`);
  return reply.result;
};

const allTasks = (s) => s.sections.flatMap((section) => section.items);
const task = (s, title) => {
  const found = allTasks(s).find((item) => item.title === title);
  if (!found) throw new Error(`no task titled "${title}" in ${s.query.title}`);
  return found;
};
const entry = (s, title) => s.calendar.entries.find((item) => item.kind === 'block' && item.title === title);
// The grid's columns for today, tomorrow and the day after, and the scale
// that puts all three on screen. A week does unless today is late in it; then
// three days starting today do. Set once, before the first check.
let D = [2, 3, 4];
let SCALE = 'week';
// "23@16:00" for 4 pm on the day `offset` days from today.
const at = (offset, time) => { const d = new Date(); d.setDate(d.getDate() + offset); return `${d.getDate()}@${time}`; };
const nextDay = (ms) => { const d = new Date(ms); d.setDate(d.getDate() + 1); return d.getTime(); };
const clock = (ms) => { const d = new Date(ms); return `${d.getDate()}@${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`; };

// What the tasks are, leaving out what is merely selected or on show: a
// press selects before it drags, and that is a new version of the state long
// before the drop has been filed.
// Keys sorted, because the app does not promise an order for them and two
// snapshots of the same tasks would otherwise look different.
const stable = (value) => JSON.stringify(value, (_, v) => (
  v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, v[k]])) : v));
const data = (s) => stable([s.sections, s.calendar.entries, s.calendar.allDay, s.sidebar]);

// Until the app's tasks differ from `before`, or it gives up.
async function changed(before, what = 'a change') {
  for (let i = 0; i < 60; i += 1) {
    const now = await state();
    if (data(now) !== data(before)) { await settle(now.version); return now; }
    await page.waitForTimeout(50);
  }
  throw new Error(`nothing changed: ${what}`);
}

// Until the app's state answers to `test`. The snapshot is rebuilt a frame
// after a change, so the state read straight after a call is the old one.
async function until(test, what) {
  for (let i = 0; i < 60; i += 1) {
    const now = await state();
    if (test(now)) return now;
    await page.waitForTimeout(50);
  }
  throw new Error(`never happened: ${what}`);
}

// Until the page has drawn that version.
async function settle(version) {
  await page.waitForFunction((v) => window.C && C.state && C.state.version >= v && !C.settling, version, { timeout: 4000 });
  await page.waitForTimeout(60);
}

async function undo(times = 1) {
  for (let i = 0; i < times; i += 1) {
    const before = await state();
    await call('undo');
    await changed(before, 'undo');
  }
}

// ---- Where things are on the page -----------------------------------------

const box = async (selector) => {
  const b = await page.locator(selector).first().boundingBox();
  if (!b) throw new Error(`nothing on screen matches ${selector}`);
  return b;
};
const centre = async (selector) => { const b = await box(selector); return { x: b.x + b.width / 2, y: b.y + b.height / 2 }; };
const row = (id) => `.row[data-id="${id}"]`;
const block = (id) => `.entry.block[data-block="${id}"]`;

// The point on the grid for a day column and a time, scrolling it into view.
async function gridPoint(day, minutes, { scroll = true } = {}) {
  return page.evaluate(({ day, minutes, scroll }) => {
    const g = C.grid();
    if (scroll) {
      const y = minutes / 60 * g.hh;
      if (y < g.scroll.scrollTop + 60 || y > g.scroll.scrollTop + g.scroll.clientHeight - 60) {
        g.scroll.scrollTop = Math.max(0, y - g.scroll.clientHeight / 2);
      }
    }
    const fresh = C.grid();
    return {
      x: fresh.rect.left + (day + 0.5) * fresh.colWidth,
      y: fresh.rect.top + minutes / 60 * fresh.hh,
    };
  }, { day, minutes, scroll });
}

// Press, travel, and optionally look at the page before letting go.
async function drag(from, to, { steps = 12, during, hold = 0, release = true } = {}) {
  await page.mouse.move(from.x, from.y);
  await page.mouse.down();
  for (let i = 1; i <= steps; i += 1) {
    await page.mouse.move(from.x + (to.x - from.x) * i / steps, from.y + (to.y - from.y) * i / steps);
  }
  await page.waitForTimeout(40 + hold);
  const seen = during ? await during() : undefined;
  if (release) await page.mouse.up();
  return seen;
}

const ghost = () => page.evaluate(() => {
  const node = document.querySelector('.cal-overlay .ghost');
  const guide = document.querySelector('.cal-overlay .guide');
  return node ? { label: node.querySelector('b').textContent, guide: guide ? guide.textContent : null, line: !!guide } : null;
});

// ---- The checks ------------------------------------------------------------

function expect(actual, wanted, what) {
  const a = JSON.stringify(actual); const w = JSON.stringify(wanted);
  if (a !== w) throw new Error(`${what}: got ${a}, wanted ${w}`);
}
function ok(condition, what) { if (!condition) throw new Error(what); }

const checks = [];
const check = (name, body) => checks.push({ name, body });

check('a task dragged onto the grid shows where it will land, and lands there', async () => {
  const before = await state();
  const moving = task(before, 'Reply to Mina about the lease');
  const to = await gridPoint(D[0], 16 * 60);
  const seen = await drag(await centre(row(moving.id)), to, { during: ghost });
  ok(seen, 'no landing block was drawn while over the grid');
  expect(seen.label, '4:00 – 4:15 PM', 'label on the landing block');
  ok(seen.line, 'no line across to the hours');
  const after = await changed(before, 'the block');
  const placed = task(after, moving.title).block;
  ok(placed, 'the task has no block after the drop');
  expect([clock(placed.start), clock(placed.end)], [at(0, '16:00'), at(0, '16:15')], 'where it was filed');
  await undo();
  ok(!task(await state(), moving.title).block, 'undo left the block in place');
});

check('a drop between lines snaps to the nearest quarter hour', async () => {
  const before = await state();
  const moving = task(before, 'Fix the sidebar width jump');
  const to = await gridPoint(D[2], 13 * 60 + 22);
  const seen = await drag(await centre(row(moving.id)), to, { during: ghost });
  expect(seen && seen.label, '1:15 – 1:45 PM', 'label on the landing block');
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect([found.day, clock(found.start), clock(found.end)], [D[2], at(2, '13:15'), at(2, '13:45')], 'where it was filed');
  await undo();
});

check('a task with no estimate gets the default length', async () => {
  const before = await state();
  const moving = task(before, 'Book the dentist');
  const to = await gridPoint(D[1], 16 * 60 + 30);
  await drag(await centre(row(moving.id)), to);
  const after = await changed(before);
  const placed = entry(after, moving.title);
  expect([placed.day, (placed.end - placed.start) / MIN], [D[1], before.prefs.defaultEstimate], 'day and length in minutes');
  await undo();
});

check('a block moves to another day and time, keeping its length and the point it was held by', async () => {
  const before = await state();
  const moving = entry(before, 'Review calendar drag behaviour');   // today 14:00–15:00
  const from = await gridPoint(D[0], 14 * 60 + 30);                      // held by its middle
  const to = await gridPoint(D[2], 11 * 60 + 30, { scroll: false });     // so its top goes to 11:00
  const seen = await drag(from, to, { during: ghost });
  expect(seen && seen.label, '11:00 AM – 12:00 PM', 'label while moving');
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect([found.day, clock(found.start), clock(found.end)], [D[2], at(2, '11:00'), at(2, '12:00')], 'where it was filed');
  await undo();
  const back = entry(await state(), moving.title);
  expect([back.day, clock(back.start)], [D[0], at(0, '14:00')], 'after undo');
});

check('pulling the bottom edge makes a block longer, and the estimate follows', async () => {
  const before = await state();
  const moving = entry(before, 'Review calendar drag behaviour');
  await gridPoint(D[0], 14 * 60 + 30);
  const b = await box(block(moving.id));
  const to = await gridPoint(D[0], 16 * 60 + 15, { scroll: false });
  const seen = await drag({ x: b.x + b.width / 2, y: b.y + b.height - 2 }, { x: to.x + 60, y: to.y }, { during: ghost });
  expect(seen && seen.label, '2:00 – 4:15 PM · 2h 15m', 'label while resizing');
  expect(seen.guide, '4:15 PM', 'the margin reads the edge being moved');
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect([found.day, clock(found.start), clock(found.end)], [D[0], at(0, '14:00'), at(0, '16:15')], 'where it ended up');
  expect(task(after, moving.title).estimate, 135, 'estimate');
  await undo();
});

check('pulling the top edge moves the start and leaves the end alone', async () => {
  const before = await state();
  const moving = entry(before, 'Review calendar drag behaviour');
  await gridPoint(D[0], 14 * 60);
  const b = await box(block(moving.id));
  const to = await gridPoint(D[0], 13 * 60 + 15, { scroll: false });
  await drag({ x: b.x + b.width / 2, y: b.y + 2 }, to);
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect([clock(found.start), clock(found.end)], [at(0, '13:15'), at(0, '15:00')], 'where it ended up');
  await undo();
});

check('a fifteen-minute block can still be resized from its bottom edge', async () => {
  const before = await state();
  const moving = entry(before, 'Call the bank');   // tomorrow 11:00–11:15
  await gridPoint(D[1], 11 * 60);
  const b = await box(block(moving.id));
  const to = await gridPoint(D[1], 12 * 60, { scroll: false });
  await drag({ x: b.x + b.width / 2, y: b.y + b.height - 1 }, to);
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect([clock(found.start), clock(found.end)], [at(1, '11:00'), at(1, '12:00')], 'where it ended up');
  await undo();
});

check('a fifteen-minute block can still be moved by its middle', async () => {
  const before = await state();
  const moving = entry(before, 'Call the bank');
  await gridPoint(D[1], 11 * 60);
  const from = await centre(block(moving.id));
  const to = await gridPoint(D[1], 12 * 60 + 7, { scroll: false });
  await drag(from, { x: to.x, y: to.y });
  const after = await changed(before);
  const found = entry(after, moving.title);
  expect((found.end - found.start) / MIN, 15, 'length after a move');
  expect(clock(found.start), at(1, '12:00'), 'where it went');
  await undo();
});

check('a block dragged back onto the list comes off the calendar', async () => {
  const before = await state();
  const moving = entry(before, 'Draft the release notes');
  await gridPoint(D[0], 10 * 60);
  const from = await centre(block(moving.id));
  const list = await box('.pane.list .list-scroll');
  const hint = await drag(from, { x: list.x + list.width / 2, y: list.y + list.height * 0.6 }, {
    during: () => page.evaluate(() => getComputedStyle(document.querySelector('.unschedule-hint')).display !== 'none'),
  });
  ok(hint, 'nothing on the list said that dropping there takes it off the calendar');
  const after = await changed(before);
  ok(!entry(after, moving.title), 'the block is still on the grid');
  ok(task(after, moving.title), 'the task itself went away');
  await undo();
  ok(entry(await state(), moving.title), 'undo did not put the block back');
});

check('a task dropped on a day heading gets that day and no time', async () => {
  const before = await state();
  const moving = task(before, 'Fix the sidebar width jump');
  const head = await centre(`[data-dayhead="${D[2]}"]`);
  await drag(await centre(row(moving.id)), head);
  const after = await changed(before);
  const lane = after.calendar.allDay[D[2]].tasks.map((item) => item.title);
  ok(lane.includes(moving.title), `that day's lane holds ${JSON.stringify(lane)}`);
  await undo();
});

check('holding a drag at the bottom of the grid scrolls it', async () => {
  const before = await state();
  const moving = task(before, 'Book the dentist');
  const view = await box('.cal-scroll');
  await page.evaluate(() => { document.querySelector('.cal-scroll').scrollTop = 300; });
  const top = () => page.evaluate(() => document.querySelector('.cal-scroll').scrollTop);
  const start = await top();
  const edge = { x: view.x + view.width * 0.6, y: view.y + view.height - 8 };
  const scrolled = await drag(await centre(row(moving.id)), edge, { hold: 500, during: top, release: false });
  ok(scrolled > start + 40, `scrolled from ${start} to ${scrolled}`);
  await page.keyboard.press('Escape');
  await page.mouse.up();
  await page.waitForTimeout(150);
  ok(data(await state()) === data(before), 'Escape should leave every task as it was');
  ok(!(await page.locator('.drag-chip').count()), 'the drag chip outlived the drag');
});

check('rows reorder by dragging', async () => {
  const before = await state();
  const titles = (s) => allTasks(s).map((item) => item.title);
  const moving = task(before, 'Book the dentist');
  const anchor = task(before, 'Buy a birthday present for Sam');
  const b = await box(row(anchor.id));
  const line = await drag(await centre(row(moving.id)), { x: b.x + 120, y: b.y + b.height - 6 }, {
    during: () => page.locator('.row.drop-after').count(),
  });
  expect(line, 1, 'rows showing an insertion line');
  const after = await changed(before);
  const order = titles(after);
  expect(order.indexOf(moving.title), order.indexOf(anchor.title) + 1, 'position after the drop');
  await undo();
  expect(titles(await state()), titles(before), 'order after undo');
});

check('a task dropped on a project in the sidebar moves there', async () => {
  const before = await state();
  const moving = task(before, 'Renew the domain');
  const reading = before.sidebar.projects.find((project) => project.name === 'Reading');
  const target = await centre(`.sb-item[data-list="project.${reading.id}"]`);
  const lit = await drag(await centre(row(moving.id)), target, { during: () => page.locator('.sb-item.drop').count() });
  expect(lit, 1, 'sidebar rows lit as a target');
  const after = await changed(before);
  expect(task(after, moving.title).project.name, 'Reading', 'project');
  await undo();
});

check('the three layouts change the panes and never the window', async () => {
  const widths = () => page.evaluate(() => ({
    list: Math.round(document.querySelector('.pane.list').getBoundingClientRect().width),
    cal: Math.round(document.querySelector('.pane.cal').getBoundingClientRect().width),
    main: Math.round(document.querySelector('.main').getBoundingClientRect().width),
    window: innerWidth,
    switchRight: Math.round(innerWidth - document.querySelector('.layout-switch').getBoundingClientRect().right),
  }));
  const press = async (layout) => { await page.click(`[data-action="set-layout"][data-layout="${layout}"]`); await page.waitForTimeout(450); return widths(); };
  const split = await widths();
  const calendar = await press('calendar');
  expect([calendar.list, calendar.cal, calendar.window], [0, calendar.main, split.window], 'calendar alone');
  await until((s) => s.ui.layout === 'calendar', 'the app remembering the layout');
  const list = await press('list');
  expect([list.list, list.cal, list.window], [list.main, 0, split.window], 'list alone');
  const again = await press('split');
  expect([again.list, again.cal], [split.list, split.cal], 'back to side by side');
  expect([calendar.switchRight, list.switchRight, again.switchRight], [split.switchRight, split.switchRight, split.switchRight], 'the switch stays in its corner');
});

check('the sidebar folds away and comes back, and its edge can be dragged', async () => {
  const width = () => page.evaluate(() => {
    const r = document.querySelector('.sidebar').getBoundingClientRect();
    return { visible: Math.round(Math.max(0, r.right)), main: Math.round(document.querySelector('.main').getBoundingClientRect().left) };
  });
  const open = await width();
  await page.click('.sidebar [data-action="toggle-sidebar"]');
  await page.waitForTimeout(450);
  expect(await width(), { visible: 0, main: 0 }, 'folded');
  await until((s) => s.ui.sidebar === false, 'the app remembering the sidebar is folded');
  await page.click('.pane.first [data-action="toggle-sidebar"]');
  await page.waitForTimeout(450);
  expect(await width(), open, 'unfolded');
  const handle = await centre('[data-resize="sidebar"]');
  await drag(handle, { x: handle.x + 50, y: handle.y });
  await page.waitForTimeout(400);
  expect((await width()).visible, open.visible + 50, 'after dragging its edge 50 to the right');
  await until((s) => s.ui.sizes.sidebar === open.visible + 50, 'the app remembering the new width');
  await page.reload();
  await page.waitForSelector('.row[data-id]');
  expect((await width()).visible, open.visible + 50, 'the width after the page is loaded again');
  const moved = await centre('[data-resize="sidebar"]');
  await drag(moved, { x: moved.x - 50, y: moved.y });
  await page.waitForTimeout(400);
});

check('a window too narrow for the sidebar gives it up and keeps the layout whole', async () => {
  const measure = () => page.evaluate(() => {
    const right = (selector) => Math.round(document.querySelector(selector).getBoundingClientRect().right);
    const width = (selector) => Math.round(document.querySelector(selector).getBoundingClientRect().width);
    return {
      sidebar: Math.max(0, right('.sidebar')), main: Math.round(document.querySelector('.main').getBoundingClientRect().left),
      list: width('.pane.list'), cal: width('.pane.cal'), switchInside: right('.layout-switch') <= innerWidth,
    };
  });
  const wide = await measure();
  try {
    await page.setViewportSize({ width: 660, height: 600 });
    await page.waitForTimeout(450);
    const narrow = await measure();
    expect([narrow.sidebar, narrow.main, narrow.switchInside], [0, 0, true], 'sidebar, content edge, and whether the switch is on screen');
    ok(narrow.list >= 280 && narrow.cal >= 360, `panes were ${narrow.list} and ${narrow.cal} wide`);

    // The scales lost their buttons to the squeeze; the title has them now.
    ok(!(await page.locator('.segmented.scales').isVisible()), 'the scale buttons are still showing');
    await page.click('.cal-title');
    await page.locator('.menu .menu-item', { hasText: /^Day$/ }).click();
    await until((s) => s.calendar.days.length === 1, 'one day on the grid');
    await page.click('.cal-title');
    await page.locator('.menu .menu-item', { hasText: SCALE === 'week' ? 'Week' : '3 Days' }).click();
    await until((s) => s.calendar.scale === SCALE, 'the scale it started on');
    await page.waitForTimeout(150);

    await page.click('.pane.first [data-action="toggle-sidebar"]');
    await page.waitForTimeout(400);
    const over = await measure();
    expect([over.sidebar, over.main], [wide.sidebar, 0], 'the sidebar over the content, which has not moved');
    ok((await state()).ui.sidebar, 'sliding it over was saved as a setting');

    await page.mouse.click(640, 400);
    await page.waitForTimeout(400);
    expect((await measure()).sidebar, 0, 'after pressing on the content');
  } finally {
    await page.setViewportSize({ ...WINDOW });
    await page.waitForTimeout(450);
  }
  expect(await measure(), wide, 'back at full width');
});

check('Upcoming starts with today, goes a day at a time for a week, and then by the month', async () => {
  const ids = (s) => s.sections.flatMap((section) => section.items.map((item) => item.id));
  const today = await state();
  expect(today.query.selection, 'smart.today', 'the list the checks start on');
  try {
    await page.click('.sb-item[data-list="smart.upcoming"]');
    const s = await until((now) => now.query.selection === 'smart.upcoming' && now.sections.length > 1, 'Upcoming');
    ok(ids(today).every((id) => ids(s).includes(id)), 'something in Today is not in Upcoming');
    const days = s.sections.filter((section) => section.date);
    expect(days.length, 8, 'today and the seven days after it');
    expect(days.slice(0, 2).map((section) => section.title), ['Today', 'Tomorrow'], 'the first two');
    await page.waitForFunction(() => document.querySelectorAll('.section-head').length >= 8);

    // Nothing was past the week in what it held before; now it is all there.
    const subject = task(s, 'Clean the bike chain');
    const far = new Date(); far.setHours(0, 0, 0, 0); far.setDate(far.getDate() + 45);
    await call('setWhen', { ids: [subject.id], date: far.getTime(), includesTime: false });
    try {
      const later = await until((now) => now.sections.some((section) => !section.date && section.id !== 'past-due'
        && section.items.some((item) => item.id === subject.id)), 'the month it went to');
      await settle(later.version);
      ok(await page.textContent(row(subject.id) + ' .row-time'), 'a month does not say which day');
      ok(!later.sections.some((section) => !section.date && section.quickAdd), 'a place to add a task that would get no date');
    } finally {
      await undo();
    }
  } finally {
    await call('setSelection', { key: 'smart.today' });
    await until((now) => now.query.selection === 'smart.today', 'back on Today');
  }
});

check('Anytime is what has no day, and no row repeats its heading', async () => {
  const text = (id, part) => page.evaluate(([q, p]) => { const n = document.querySelector(q + ' ' + p); return n ? n.textContent : ''; }, [row(id), part]);
  const grouped = (key) => until((s) => s.query.selection === key, key);
  let was = null;
  try {
    // Under Today, a task for today has nothing to say but its hour.
    let s = await state();
    expect(await text(task(s, 'Book the dentist').id, '.row-time'), '', 'the day, on Today');
    ok(/10/.test(await text(task(s, 'Draft the release notes').id, '.row-time')), 'the hour went with it');

    await call('setSelection', { key: 'smart.upcoming' });
    s = await grouped('smart.upcoming'); await settle(s.version);
    expect(await text(task(s, 'Clean the bike chain').id, '.row-time'), '', 'the day, under that day');
    ok(await text(task(s, 'Renew the domain').id, '.row-time'), 'how late it is, which Past Due does not say');

    await call('setSelection', { key: 'smart.anytime' });
    s = await grouped('smart.anytime');
    was = s.query.grouping;
    expect(allTasks(s).filter((item) => item.due || item.block).map((item) => item.title), [], 'dated work in Anytime');
    ok(task(s, 'Sort the photo library'), 'undated work is there');
    await call('setGrouping', { value: 'project' });
    s = await until((now) => now.query.grouping === 'project' && now.sections.length > 1, 'by project'); await settle(s.version);
    expect(s.sections[0].id, 'no-project', 'what comes first');
    const heads = await page.evaluate(() => Array.from(document.querySelectorAll('.section-head span:first-of-type')).map((node) => node.textContent));
    ok(heads.includes('Home') && !heads.includes('No Project'), `the headings: ${heads}`);
    const photo = task(s, 'Sort the photo library').id;
    expect(await text(photo, '.row-meta'), '', 'the project, under that project');
    const high = (id) => page.evaluate((q) => document.querySelector(q).getBoundingClientRect().height, row(id));
    ok(await high(photo) < await high(task(s, 'Sketch the detail panel').id), 'a row with nothing more to say is one line');
  } finally {
    if (was !== null) { await call('setGrouping', { value: was }); await until((s) => s.query.grouping === was, 'grouped as it was'); }
    await call('setSelection', { key: 'smart.today' });
    await until((now) => now.query.selection === 'smart.today', 'back on Today');
  }
});

check('a task in the calendar opens on one press, in a card that moves nothing', async () => {
  const s = await state();
  const subject = task(s, 'Book the dentist');
  const widths = () => page.evaluate(() => ['.sidebar', '.pane.list', '.pane.cal'].map((q) => Math.round(document.querySelector(q).getBoundingClientRect().width)));
  const item = `.day-item[data-id="${subject.id}"]`;
  try {
    await call('setLayout', { value: 'calendar' });
    await call('calendar', { scale: 'month' });
    await page.waitForSelector(item);
    await page.waitForTimeout(450);
    const before = await widths();
    await page.click(item + ' .name');
    await page.waitForSelector(`.detail-open .detail[data-id="${subject.id}"]`);
    await page.waitForTimeout(250);
    expect(await widths(), before, 'the panes with a task open');
    const [card, at] = [await box('.detail'), await box(item)];
    ok(card.x >= at.x + at.width || card.x + card.width <= at.x, `the card covers what it is about: ${JSON.stringify([card, at])}`);
    ok(card.y >= 0 && card.y + card.height <= WINDOW.height, 'the card runs off the window');
    const arrow = await box('.detail .arrow');
    ok(Math.abs(arrow.y + arrow.height / 2 - at.y - at.height / 2) < 12, 'the arrow is not at the task');
    if (shots) await page.screenshot({ path: `${shots}/card-task.png` });

    // Something changed in it leaves it where it is.
    await page.click('.detail [data-action="prop-priority"]');
    await menuItem('High').click();
    await until((now) => now.detail && now.detail.priority === 3, 'the priority');
    const after = await box('.detail');
    expect([after.x, after.y], [card.x, card.y], 'the card after a change made in it');
    await undo();

    // A press anywhere else puts it away.
    await page.mouse.click(at.x + 10, WINDOW.height - 8);
    await until((now) => !now.detail, 'a press outside closing it');
    await page.waitForFunction(() => !document.querySelector('#app.detail-open'));
  } finally {
    await call('inspect', {});
    await call('select', { ids: [] });
    await call('calendar', { scale: SCALE });
    await call('calendar', { today: true });
    await call('setLayout', { value: 'split' });
    await until((now) => now.ui.layout === 'split' && now.calendar.scale === SCALE, 'the window as it was');
    await page.waitForTimeout(450);
  }
});

check('an event from the system\'s calendar opens too, and says where and what', async () => {
  // The scratch copy has no calendar to read, so what one would say is put in
  // on the way to the page. Everything after that is the page's own.
  const midnight = new Date(); midnight.setHours(0, 0, 0, 0);
  const hour = (h) => midnight.getTime() + h * 60 * MIN;
  const stay = { id: 'stay', title: 'Stay at the lake', color: '#A2845E', start: hour(0), end: hour(72) - 1000, calendar: 'Life' };
  const dinner = { id: 'dinner', title: 'Dinner <b>with</b> Jo', color: '#34C759', start: hour(17), end: hour(18), ends: hour(18), calendar: 'Daily' };
  const asked = [];
  await page.route('**/api/state', async (route) => {
    const reply = await route.fetch();
    const s = await reply.json();
    s.calendar.days.forEach((day, index) => {
      if (day >= stay.start && day < stay.end) s.calendar.allDay[index].events.push(stay);
      if (day === hour(0)) s.calendar.busy.push({ ...dinner, day: index });
    });
    await route.fulfill({ json: s });
  });
  await page.route('**/api/call', async (route) => {
    const { action, args } = route.request().postDataJSON();
    if (action !== 'eventDetails') return route.continue();
    asked.push(args);
    return route.fulfill({ json: { ok: true, result: { location: '12 Shore Road', url: 'https://example.com/stay', people: ['Jo Park'], notes: '<p>Key is <b>under</b> the mat<img src=x onerror="window.broken=1"></p><p>Call first</p>' } } });
  });
  const facts = () => page.locator('.detail.event .fact').allTextContents();
  try {
    await call('calendar', { scale: 'month' });
    await call('setLayout', { value: 'calendar' });
    const today = `[data-dayhead="${(await until((now) => now.calendar.scale === 'month', 'a month')).calendar.days.indexOf(hour(0))}"]`;
    await page.waitForSelector(`${today} [data-event="stay"]`);
    await page.waitForTimeout(450);
    await page.click(`${today} [data-event="stay"]`);
    await page.waitForSelector('.detail.event .detail-notes');
    expect(await page.textContent('.detail .detail-title'), 'Stay at the lake', 'the title');
    const said = await facts();
    ok(said[0].includes(' – '), `three days read "${said[0]}"`);
    expect(said.slice(1), ['Life', '12 Shore Road', 'https://example.com/stay', 'Jo Park'], 'the rest of it');
    expect((await page.textContent('.detail .detail-notes')).trim(), 'Key is under the mat\nCall first', 'notes written as a web page');
    expect(asked[0], { id: 'stay', start: stay.start }, 'which one was asked about');
    expect(await page.locator('.day-item.event.selected').count(), 1, 'the days marked as open');
    await page.waitForTimeout(200);
    if (shots) await page.screenshot({ path: `${shots}/card-event.png` });

    // A task takes its place at one press, and it a task's.
    const first = `.month-cell${today} .day-item.task`;
    const id = await page.getAttribute(first, 'data-id');
    await page.click(first + ' .name', { timeout: 4000 });
    await page.waitForSelector(`.detail[data-id="${id}"]`);
    await page.click(`${today} [data-event="stay"]`, { timeout: 4000 });
    await page.waitForSelector('.detail.event');
    await until((now) => !now.detail, 'the task closing');
    await page.click(first + ' .name', { timeout: 4000 });
    await page.waitForSelector(`.detail[data-id="${id}"]`);
    await page.keyboard.press('Escape');
    await until((now) => !now.detail, 'the task closing again');
    await until((now) => !now.detail, 'the task closing');

    // And on the hours.
    await call('calendar', { scale: 'day' });
    await page.waitForSelector('.entry.busy[data-event="dinner"]');
    await gridPoint(0, 17 * 60 + 30);
    await page.click('.entry.busy[data-event="dinner"]');
    await page.waitForSelector('.detail.event');
    expect(await page.textContent('.detail .detail-title'), 'Dinner <b>with</b> Jo', 'a title is not markup');
    ok((await facts())[0].includes('5:00 – 6:00 PM'), `an hour reads "${(await facts())[0]}"`);
    ok(!(await page.evaluate(() => window.broken)), 'something in the notes ran');
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !document.querySelector('#app.detail-open'));
  } finally {
    await page.unroute('**/api/state');
    await page.unroute('**/api/call');
    await call('inspect', {});
    await call('select', { ids: [] });
    await call('calendar', { scale: SCALE });
    await call('calendar', { today: true });
    await call('setLayout', { value: 'split' });
    await until((now) => now.ui.layout === 'split' && now.calendar.scale === SCALE, 'the window as it was');
    await page.waitForTimeout(450);
  }
});

check('a phone shows one thing at a time, and nothing wider than itself', async () => {
  const s = await state();
  const subject = task(s, 'Book the dentist');
  const left = (selector) => page.evaluate((q) => Math.round(document.querySelector(q).getBoundingClientRect().left), selector);
  const overflow = () => page.evaluate(() => Array.from(document.querySelectorAll('.pane-head button, .detail-head button, .prop, .composer-field, .dayhead'))
    .filter((node) => { const r = node.getBoundingClientRect(); return r.width && r.left >= 0 && r.left < innerWidth && r.right > innerWidth + 1; }).map((node) => node.outerHTML.slice(0, 60)));
  try {
    await page.setViewportSize({ width: 390, height: 720 });
    await page.waitForTimeout(400);
    expect(await page.evaluate(() => Array.from(document.querySelectorAll('.pane.list .layout-switch button')).map((node) => node.dataset.layout)), ['list', 'calendar'], 'the layouts offered');
    expect(await page.evaluate(() => Math.round(document.querySelector('.pane.list').getBoundingClientRect().width)), 390, 'the list');
    expect(await overflow(), [], 'cut off in the list');

    await page.click('.pane.list [data-action="toggle-sidebar"]');
    await page.waitForTimeout(350);
    expect(await left('.sidebar'), 0, 'the sidebar over the list');
    await page.click('.sb-item[data-list="smart.upcoming"]');
    await until((now) => now.query.selection === 'smart.upcoming', 'the list picked in the sidebar');
    await page.waitForTimeout(350);
    ok(await left('.sidebar') < -200, 'the sidebar stayed out after a list was picked');
    await call('setSelection', { key: 'smart.today' });
    await page.waitForSelector(row(subject.id));

    await call('inspect', { id: subject.id });
    await page.waitForFunction(() => document.querySelector('#app.detail-open'));
    await page.waitForTimeout(350);
    expect(await left('.detail'), 0, 'an open task lies over all of it');
    expect(await overflow(), [], 'cut off in the task');
    await page.click('[data-action="detail-close"]');
    await until((now) => !now.detail, 'the task closed');
    await page.waitForTimeout(350);

    await page.click('.pane.list [data-layout="calendar"]');
    await page.waitForTimeout(400);
    expect(await page.evaluate(() => Math.round(document.querySelector('.pane.cal').getBoundingClientRect().width)), 390, 'the calendar');
    expect(await overflow(), [], 'cut off in the calendar');
    await page.evaluate(() => C.setScale('month'));
    const month = await until((now) => now.calendar.scale === 'month', 'a month on the phone');
    await page.waitForSelector('.month.small');
    expect(await overflow(), [], 'cut off in the month');
    const marked = month.calendar.days.indexOf(month.today);
    expect(await page.locator(`.month-cell[data-dayhead="${marked}"] .marks i`).count(), 4, 'marks on today');
    ok((await onDay(marked)).includes('Book the dentist'), 'today\'s list is not under the month');
    await drag(await centre(`.month-list .day-item[data-id="${subject.id}"]`), await centre(`.month-cell[data-dayhead="${nearby(month)}"]`));
    await until((now) => now.calendar.allDay[nearby(month)].tasks.some((item) => item.id === subject.id), 'the one dragged up onto another day');
    await undo();
    await page.evaluate((scale) => C.setScale(scale), SCALE);
    await until((now) => now.calendar.scale === SCALE, 'the scale it started on');
    await page.click('.pane.cal [data-layout="list"]');
  } finally {
    await call('calendar', { scale: SCALE });
    await call('calendar', { today: true });
    await call('setSelection', { key: 'smart.today' });
    await call('select', { ids: [] });
    await call('setLayout', { value: 'split' });
    await page.setViewportSize({ ...WINDOW });
    await until((now) => now.ui.layout === 'split' && now.query.selection === 'smart.today', 'the window as it was');
    await page.waitForTimeout(450);
  }
});

check('a task\'s card opens beside the list, and what is typed there is kept', async () => {
  const before = await state();
  const subject = task(before, 'Buy a birthday present for Sam');
  const outer = await page.evaluate(() => [innerWidth, innerHeight]);
  try {
    await page.dblclick(row(subject.id) + ' .row-title');
    await page.waitForSelector('.detail [data-role="detail-title"]');
    await page.waitForTimeout(400);
    expect(await page.evaluate(() => [innerWidth, innerHeight]), outer, 'window size with the panel open');
    const panel = await box('.detail');
    ok(panel.x + panel.width <= outer[0] + 1 && panel.width > 300, `panel is at ${JSON.stringify(panel)}`);

    const title = page.locator('.detail [data-role="detail-title"]');
    await title.click();
    await title.evaluate((node) => node.setSelectionRange(node.value.length, node.value.length));
    await page.keyboard.type(' (books)');
    // No return: clicking away has to be enough.
    await page.locator('.detail [data-role="detail-notes"]').click();
    const after = await changed(before, 'the title');
    ok(allTasks(after).some((item) => item.title === subject.title + ' (books)'), 'the title typed without a return was lost');

    // Escape straight out of the notes, inside the half second they wait
    // before saving themselves.
    await page.keyboard.type('Ask Jo what he has read.');
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !document.querySelector('#app.detail-open'), null, { timeout: 3000 });
    await until((s) => !s.detail, 'the app hearing that the panel closed');
    await call('inspect', { id: subject.id });
    const reopened = await until((s) => s.detail, 'the panel opening again');
    expect(reopened.detail.notes, 'Ask Jo what he has read.', 'notes typed just before closing');
  } finally {
    await call('inspect', {});
    await call('rename', { id: subject.id, title: subject.title });
    await call('setNotes', { id: subject.id, notes: '' });
  }
});

check('the composer files a task into the list it is under', async () => {
  const before = await state();
  await page.click('[data-role="composer"]');
  await page.keyboard.type('Water the plants ~20m !2');
  await page.keyboard.press('Enter');
  const after = await changed(before);
  const made = task(after, 'Water the plants');
  expect([made.estimate, made.priority, made.due && made.due.text], [20, 2, 'Today'], 'what was understood');
  expect(await page.inputValue('[data-role="composer"]'), '', 'the field afterwards');
  await page.keyboard.press('Escape');
  await undo();
  ok(!allTasks(await state()).some((item) => item.title === 'Water the plants'), 'undo left the task');
});

check('the keyboard walks the list, completes, and undoes', async () => {
  const before = await state();
  const ids = allTasks(before).map((item) => item.id);
  await page.click(row(ids[0]) + ' .row-title');
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('ArrowDown');
  await page.waitForTimeout(120);
  expect(await page.evaluate(() => C.ui.selection), [ids[2]], 'selection after two arrows');
  await page.keyboard.press(' ');
  const after = await changed(before);
  ok(!allTasks(after).some((item) => item.id === ids[2] && !item.done), 'space did not complete the task');
  await page.keyboard.press('Meta+z');
  const back = await changed(after, 'undo from the keyboard');
  ok(allTasks(back).some((item) => item.id === ids[2] && !item.done), '⌘Z did not bring it back');
  await page.keyboard.press('Escape');
});

check('a right-click offers the task menu, and its choices take', async () => {
  const before = await state();
  const subject = task(before, 'Read chapter 4');
  await page.click(row(subject.id) + ' .row-title', { button: 'right' });
  await page.waitForSelector('.menu');
  const labels = await page.locator('.menu > .menu-item').allTextContents();
  ok(labels.length >= 4, `menu had ${JSON.stringify(labels)}`);
  await page.locator('.menu .menu-item', { hasText: 'Priority' }).first().hover();
  await page.locator('.menu .menu-item', { hasText: 'High' }).first().click();
  const after = await changed(before);
  expect(task(after, subject.title).priority, 3, 'priority');
  ok(!(await page.locator('.menu').count()), 'the menu stayed open');
  await undo();
});

check('arrows move a selected block; shift-arrows change its length', async () => {
  const before = await state();
  const moving = entry(before, 'Plan next week');   // tomorrow 9:30–10:00
  await gridPoint(D[1], 9 * 60 + 30);
  await page.click(block(moving.id));
  await page.keyboard.press('ArrowDown');
  let after = await changed(before);
  expect(clock(entry(after, moving.title).start), at(1, '09:45'), 'after ↓');
  await page.keyboard.press('Shift+ArrowDown');
  after = await changed(after);
  expect([clock(entry(after, moving.title).start), clock(entry(after, moving.title).end)], [at(1, '09:45'), at(1, '10:30')], 'after ⇧↓');
  await page.keyboard.press('ArrowRight');
  after = await changed(after);
  expect(clock(entry(after, moving.title).start), at(2, '09:45'), 'after →');
  await undo(3);
  expect(clock(entry(await state(), moving.title).start), at(1, '09:30'), 'after three undos');
  await page.keyboard.press('Escape');
});

// ---- What the old window had, and this one has to as well -------------------

const openDetail = async (id) => {
  await call('inspect', { id });
  await page.waitForSelector(`.detail[data-id="${id}"] [data-role="detail-title"]`);
  await page.waitForTimeout(320);
};
const closeDetail = async () => { await call('inspect', {}); await until((s) => !s.detail, 'the panel closing'); };
const menuItem = (text) => page.locator('.menu .menu-item', { hasText: text }).first();

check('time already spent can be logged, corrected and thrown away', async () => {
  const subject = task(await state(), 'Book the dentist');
  await openDetail(subject.id);
  try {
    ok(await page.locator('.detail .hint.nothing').count(), 'an empty record says nothing about being empty');
    await page.click('.detail [data-action="log-time"]');
    await page.waitForSelector('.popover.entry-editor');
    await page.fill('.popover [name="from"]', '09:00');
    await page.fill('.popover [name="to"]', '09:50');
    await page.fill('.popover [name="note"]', 'Rang twice');
    expect(await page.textContent('.popover .length'), '50m', 'the length shown while filling it in');
    await page.click('.popover [data-do="save"]');
    let now = await until((s) => s.detail && s.detail.entries.length === 1, 'the entry');
    expect([now.detail.entries[0].seconds, now.detail.entries[0].note, now.detail.tracked], [3000, 'Rang twice', 3000], 'what was recorded');

    await page.click('.detail .entry-row');
    await page.waitForSelector('.popover.entry-editor');
    await page.fill('.popover [name="to"]', '10:15');
    await page.keyboard.press('Enter');
    now = await until((s) => s.detail && s.detail.entries[0] && s.detail.entries[0].seconds === 4500, 'the corrected length');

    await page.click('.detail .entry-row', { button: 'right' });
    await menuItem('Delete').click();
    await until((s) => s.detail && s.detail.entries.length === 0, 'the entry going');
    await call('undo');
    await until((s) => s.detail && s.detail.entries.length === 1, 'undo bringing the entry back');
    await call('redo');
    await until((s) => s.detail && s.detail.entries.length === 0, 'redo taking it away again');
  } finally {
    await closeDetail();
  }
});

check('a task can be put in Doing, which the checkbox cannot say', async () => {
  const subject = task(await state(), 'Book the dentist');
  await openDetail(subject.id);
  try {
    await page.click('.detail [data-action="prop-status"]');
    const offered = await page.locator('.menu .menu-item .label').allTextContents();
    expect(offered, ['To Do', 'Doing', 'Done', 'Cancelled'], 'the statuses offered');
    await menuItem('Doing').click();
    const now = await until((s) => s.detail && s.detail.status === 'doing', 'the status');
    await settle(now.version);
    expect((await page.textContent('.detail [data-action="prop-status"]')).trim(), 'Doing', 'what the panel says');
    ok(!now.detail.done, 'doing was filed as done');
    await undo();
    expect((await state()).detail.status, 'todo', 'after undo');
  } finally {
    await closeDetail();
  }
});

check('a new day keeps a block\'s hour, a typed time keeps its day, and any time can be set', async () => {
  const before = await state();
  const moving = entry(before, 'Review calendar drag behaviour');   // today 14:00–15:00
  await openDetail(moving.taskID);
  try {
    await page.click('.detail [data-action="prop-when"]');
    await page.waitForSelector('.popover.date-picker');
    expect(await page.inputValue('.date-picker [name="time"]'), '14:00', 'the time the picker opens on');
    await page.locator('.date-picker .quick button', { hasText: 'Tomorrow' }).click();
    let now = await until((s) => clock(entry(s, moving.title).start) === at(1, '14:00'), 'tomorrow at the same hour');
    expect((entry(now, moving.title).end - entry(now, moving.title).start) / MIN, 60, 'length after changing the day');

    await page.fill('.date-picker [name="phrase"]', '4pm');
    await page.keyboard.press('Enter');
    await until((s) => clock(entry(s, moving.title).start) === at(1, '16:00'), 'four o\'clock on the day it was already on');

    // A minute no menu of round hours would have offered.
    await page.fill('.date-picker [name="time"]', '09:20');
    await page.keyboard.press('Enter');
    now = await until((s) => clock(entry(s, moving.title).start) === at(1, '09:20'), 'twenty past nine');
    expect((entry(now, moving.title).end - entry(now, moving.title).start) / MIN, 60, 'length after changing the time');
    ok(!(await page.locator('.popover').count()), 'return in the time field left the picker open');
    await settle(now.version);

    // The day after tomorrow, by its square in the month.
    await page.click('.detail [data-action="prop-when"]');
    const target = new Date(); target.setHours(0, 0, 0, 0); target.setDate(target.getDate() + 2);
    // It opens on the month the task is in, which is tomorrow's by now.
    if (target.getDate() === 1) await page.click('.date-picker [data-step="1"]');
    await page.click(`.date-picker .days [data-day="${target.getTime()}"]:not(.out)`);
    // From here the task is read off the open panel: it is no longer today's.
    await until((s) => s.detail && s.detail.block && clock(s.detail.block.start) === at(2, '09:20'), 'the day clicked in the month');

    await page.click('.date-picker [data-do="no-time"]');
    now = await until((s) => s.detail && !s.detail.block, 'the time coming off');
    expect(new Date(now.detail.dueAt).getDate(), target.getDate(), 'the day it is still on');
    await page.keyboard.press('Escape');
    await undo(5);
    expect(clock(entry(await state(), moving.title).start), at(0, '14:00'), 'after undoing all five');
  } finally {
    await page.keyboard.press('Escape');
    await closeDetail();
    // Whatever happened above, the block goes back where the other checks
    // expect to find it.
    const left = await state();
    const where = new Date(); where.setHours(14, 0, 0, 0);
    const found = left.calendar.entries.find((item) => item.kind === 'block' && item.title === moving.title);
    if (!found) await call('setWhen', { ids: [moving.taskID], date: where.getTime(), time: true });
    else if (found.start !== where.getTime()) await call('setBlockInterval', { id: found.id, start: where.getTime(), end: where.getTime() + 60 * MIN });
  }
});

check('a task is made to repeat, and finishing it files the next one', async () => {
  const before = await state();
  const title = 'Water the plants';
  const all = (s) => s.sections.flatMap((section) => section.items).filter((item) => item.title === title);
  const pill = () => page.textContent('.detail [data-action="prop-repeat"]');
  const choose = async (label) => {
    await page.click('.detail [data-action="prop-repeat"]');
    await menuItem(label).click();
  };
  await call('setSelection', { key: 'smart.upcoming' });
  const { id } = await call('createTask', { text: `${title} every 2 weeks` });
  try {
    await until((s) => all(s).length === 1, 'the task');
    await openDetail(id);
    ok((await pill()).startsWith('Every 2 weeks on '), `what was typed came out as ${await pill()}`);
    ok(await page.locator(`.row[data-id="${id}"] .repeats`).count(), 'its row does not say that it repeats');

    await choose('Every day');
    await until((s) => s.detail && s.detail.repeat === 'Every day', 'every day');

    // Every 3 weeks on two days, chosen by pressing.
    await choose('Custom…');
    await page.selectOption('.repeat-form [name="unit"]', 'week');
    await page.fill('.repeat-form [name="every"]', '3');
    for (const day of [2, 5]) {
      const button = page.locator(`.repeat-form [data-weekday="${day}"]`);
      if (!(await button.getAttribute('class')).includes('on')) await button.click();
    }
    for (const day of [1, 3, 4, 6, 7]) {
      const button = page.locator(`.repeat-form [data-weekday="${day}"]`);
      if ((await button.getAttribute('class')).includes('on')) await button.click();
    }
    await page.click('.repeat-form [data-do="done"]');
    await until((s) => s.detail && s.detail.repeat === 'Every 3 weeks on Mon and Thu', 'two days every three weeks');

    await choose('Custom: ');
    await page.selectOption('.repeat-form [name="unit"]', 'month');
    await page.fill('.repeat-form [name="every"]', '1');
    await page.click('.repeat-form .last');
    await page.click('.repeat-form [data-do="done"]');
    const monthly = await until((s) => s.detail && s.detail.repeat === 'Every month on the last day', 'the last of the month');
    const due = new Date(monthly.detail.dueAt);
    due.setDate(due.getDate() + 1);
    expect(due.getDate(), 1, 'the day after it');

    // Until a day, which a change to how often leaves alone.
    await choose('Until…');
    await page.fill('.date-picker [name="phrase"]', 'in 900 days');
    await page.keyboard.press('Enter');
    const ending = await until((s) => s.detail && s.detail.repeating.until, 'the day it stops');
    const last = new Date(); last.setHours(0, 0, 0, 0); last.setDate(last.getDate() + 900);
    expect(ending.detail.repeating.until, last.getTime(), 'the day it stops');
    await page.click('.date-picker [data-do="done"]');
    await choose('Every day');
    const daily = await until((s) => s.detail && s.detail.repeating.often === 'Every day', 'every day again');
    expect(daily.detail.repeating.until, last.getTime(), 'when it stops, after changing how often');
    await undo();
    ok((await pill()).startsWith('Every month on the last day until '), `the button says ${await pill()}`);

    await page.click('.detail .detail-title-row [data-action="toggle-done"]');
    const after = await until((s) => all(s).some((item) => item.id !== id && !item.done), 'the next one');
    const next = all(after).filter((item) => !item.done);
    expect(next.length, 1, 'how many are still to do');
    const then = new Date(next[0].dueAt);
    then.setDate(then.getDate() + 1);
    expect([then.getDate(), (then.getMonth() - due.getMonth() + 12) % 12], [1, 1], 'a month on, on its last day');
    await undo();
    await until((s) => all(s).length === 1 && all(s)[0].id === id && !all(s)[0].done, 'undoing it taking the next one back');

    await choose('Don’t Repeat');
    await until((s) => s.detail && !s.detail.repeat, 'it not repeating');
    ok(!(await page.locator(`.row[data-id="${id}"] .repeats`).count()), 'its row still says that it repeats');
  } finally {
    await closeDetail();
    await call('delete', { ids: [id] });
    await call('setSelection', { key: before.query.selection });
  }
});

check('a deferred task says so on its face, and any day can be chosen', async () => {
  const subject = task(await state(), 'Buy a birthday present for Sam');
  await openDetail(subject.id);
  try {
    await page.click('.detail [data-action="detail-more"]');
    await menuItem('Defer Until').click();
    await page.waitForSelector('.popover.date-picker');
    ok(!(await page.locator('.date-picker .time-row').count()), 'a defer date was offered a time of day');
    await page.locator('.date-picker .quick button', { hasText: 'Next Week' }).click();
    const now = await until((s) => s.detail && s.detail.deferAt, 'the defer date');
    const want = new Date(); want.setHours(0, 0, 0, 0); want.setDate(want.getDate() + 7);
    expect(now.detail.deferAt, want.getTime(), 'the day it is deferred to');
    await page.keyboard.press('Escape');
    ok((await page.textContent('.detail [data-action="prop-defer"]')).includes('Deferred until'), 'nothing on the panel says it is deferred');
    await page.click('.detail [data-action="prop-defer"]');
    await page.click('.date-picker [data-do="clear"]');
    await until((s) => s.detail && !s.detail.deferAt, 'the defer date going');
  } finally {
    await page.keyboard.press('Escape');
    await closeDetail();
  }
});

check('notes can be read back with their emphasis drawn and their links live', async () => {
  const subject = task(await state(), 'Book the dentist');
  await call('setNotes', { id: subject.id, notes: 'Ask for **Dr Okafor**, not _the locum_.\nForm: https://example.com/new_patient_form' });
  await openDetail(subject.id);
  try {
    await until((s) => s.detail && s.detail.notes.includes('Okafor'), 'the notes');
    await page.click('.detail [data-action="notes-preview"]');
    await page.waitForSelector('.detail-notes.rendered');
    expect(await page.textContent('.detail-notes.rendered strong'), 'Dr Okafor', 'what is bold');
    expect(await page.textContent('.detail-notes.rendered em'), 'the locum', 'what is italic');
    expect(await page.getAttribute('.detail-notes.rendered a', 'href'), 'https://example.com/new_patient_form', 'where the link goes');
    ok(!(await page.locator('.detail [data-role="detail-notes"]').count()), 'the field is still showing under the preview');
    await page.click('.detail [data-action="notes-preview"]');
    expect(await page.inputValue('.detail [data-role="detail-notes"]'), 'Ask for **Dr Okafor**, not _the locum_.\nForm: https://example.com/new_patient_form', 'the notes back as typed');
  } finally {
    await call('setNotes', { id: subject.id, notes: '' });
    await closeDetail();
  }
});

check('two blocks in one stretch of time are both marked, and not once they part', async () => {
  const before = await state();
  const standing = entry(before, 'Draft the release notes');   // today 10:00–10:45
  const moving = task(before, 'Book the dentist');
  ok(!before.calendar.entries.some((item) => item.conflicts), 'something overlaps before anything was moved');
  await gridPoint(D[0], 10 * 60 + 20);
  await call('schedule', { id: moving.id, start: standing.start + 15 * MIN });
  const now = await until((s) => s.calendar.entries.filter((item) => item.conflicts).length === 2, 'both blocks marked');
  await settle(now.version);
  expect(await page.locator('.entry.block.conflict .clash').count(), 2, 'warning marks on the grid');
  // Ending as the other begins is not a clash.
  const placed = entry(now, moving.title);
  await call('setBlockInterval', { id: placed.id, start: standing.end, end: standing.end + 30 * MIN });
  const apart = await until((s) => !s.calendar.entries.some((item) => item.conflicts), 'neither marked once they only touch');
  await settle(apart.version);
  expect(await page.locator('.entry.conflict').count(), 0, 'marks left on the grid');
  await undo(2);
});

check('time that was recorded shows on the grid, opens its task, and can be deleted there', async () => {
  const before = await state();
  const subject = task(before, 'Reply to Mina about the lease');
  const start = new Date(); start.setHours(8, 0, 0, 0);
  await call('saveProgress', { id: subject.id, kind: 'session', start: start.getTime(), end: start.getTime() + 40 * MIN, note: 'Read the clause' });
  const now = await until((s) => s.calendar.entries.some((item) => item.kind === 'session' && item.taskID === subject.id), 'the session');
  await settle(now.version);
  try {
    await gridPoint(D[0], 8 * 60 + 20);
    const session = page.locator(`.entry.session[data-task="${subject.id}"]`);
    ok((await session.textContent()).includes('40m'), `the session reads "${await session.textContent()}"`);
    ok((await session.getAttribute('title')).includes('Read the clause'), 'its note is not in the tooltip');
    expect(await session.evaluate((node) => getComputedStyle(node).borderTopStyle), 'dashed', 'its edge');
    await session.click();
    await until((s) => s.detail && s.detail.id === subject.id, 'the task opening on one click');
    // From a Friday on, today's column is under the open task.
    await closeDetail();
    await page.waitForTimeout(350);
    await session.click({ button: 'right' });
    await menuItem('Delete Entry').click();
    await until((s) => !s.calendar.entries.some((item) => item.kind === 'session' && item.taskID === subject.id), 'the session going');
  } finally {
    await closeDetail();
    const left = (await state()).calendar.entries.find((item) => item.kind === 'session' && item.taskID === subject.id);
    if (left) await call('deleteProgress', { entry: left.id });
  }
});

check('the grid zooms from the title\'s menu in a narrow pane and from buttons in a wide one', async () => {
  const before = await state();
  const hh = before.prefs.hourHeight;
  const drawn = () => page.evaluate(() => Math.round(document.querySelector('.cal-body').getBoundingClientRect().height / 24));
  try {
    ok(!(await page.locator('.zoom').isVisible()), 'the zoom buttons fit beside a list — this check wants to see them folded away');
    await page.click('.cal-title');
    await menuItem('Zoom In').click();
    await until((s) => s.prefs.hourHeight === hh + 8, 'the hour height from the menu');
    expect(await drawn(), hh + 8, 'the height of an hour as drawn');

    await page.click('[data-action="set-layout"][data-layout="calendar"]');
    await page.waitForTimeout(450);
    ok(await page.locator('.zoom').isVisible(), 'no zoom buttons with the whole window to itself');
    await page.click('[data-action="cal-zoom"][data-by="-8"]');
    await until((s) => s.prefs.hourHeight === hh, 'the hour height from the button');
    expect(await drawn(), hh, 'the height of an hour as drawn');
  } finally {
    await call('setHourHeight', { value: hh });
    await page.click('[data-action="set-layout"][data-layout="split"]');
    await page.waitForTimeout(450);
  }
});

// The calendar some other way for a while, and then as every check finds it.
async function inCalendar({ layout = 'calendar', scale, hours = false, size }, body) {
  const show = (on) => page.evaluate((want) => { if (C.ui.hours !== want) C.actions['cal-hours'](); }, on);
  try {
    if (size) await page.setViewportSize(size);
    await call('setLayout', { value: layout });
    await show(hours);
    await page.evaluate((value) => C.setScale(value), scale);
    await settle((await until((s) => s.calendar.scale === scale && s.ui.layout === layout, `the calendar as a ${scale}`)).version);
    await page.waitForTimeout(450);
    await body();
  } finally {
    if (size) await page.setViewportSize({ ...WINDOW });
    await show(true);
    await call('select', { ids: [] });
    await call('setLayout', { value: 'split' });
    await call('calendar', { scale: SCALE });
    await call('calendar', { today: true });
    await settle((await until((s) => s.calendar.scale === SCALE && s.ui.layout === 'split', 'the calendar as it was')).version);
    await page.waitForTimeout(450);
  }
}
// A day of the month that is showing, other than today, and where it is in it.
const nearby = (s) => { const i = s.calendar.days.indexOf(s.today); return i + 1 < s.calendar.days.length ? i + 1 : i - 1; };
const sameClock = (ms, other) => clock(ms).split('@')[1] === clock(other).split('@')[1];
const onDay = (index) => page.evaluate((i) => Array.from(document.querySelectorAll(`[data-dayhead="${i}"] .day-item .name`)).map((n) => n.lastChild.textContent), index);

check('a small month lists all of its days, and a press goes to one', async () => {
  const months = (ms, by) => { const date = new Date(ms); return new Date(date.getFullYear(), date.getMonth() + by, 1).getTime(); };
  const start = await state();
  const far = months(start.today, 14);
  const day = (n) => new Date(new Date(far).getFullYear(), new Date(far).getMonth(), n).getTime();
  const made = [];
  try {
    for (const [text, n] of [['Early one', 3], ['Middle one', 15], ['Late one', 27]].concat(Array.from({ length: 16 }, (_, i) => [`Filler ${i + 1}`, 20]))) {
      made.push((await call('createTask', { text, day: day(n) })).id);
    }
    await inCalendar({ scale: 'month', layout: 'split', size: { width: 960, height: 760 } }, async () => {
      await page.waitForSelector('.month.small');

      // Fourteen months on, in four presses and not fourteen.
      await page.click('.cal-title');
      const years = new Date(far).getFullYear() - new Date(start.today).getFullYear();
      for (let i = 0; i < years; i += 1) await page.click('.menu-build [data-step="1"]');
      await page.click(`.menu-build [data-month="${far}"]`);
      const there = await until((s) => s.calendar.month === far, 'the month picked from the title');
      ok(!(await page.locator('.menu').count()), 'the menu stayed up after a month was picked');
      await page.waitForSelector(`.month-list[data-key="list:${far}"]`);

      const listed = await page.evaluate(() => Array.from(document.querySelectorAll('.month-list .dayhead')).map((n) => [
        new Date(C.state.calendar.days[Number(n.dataset.dayhead)]).getDate(), n.querySelectorAll('.day-item').length, !!n.querySelector('.day-field')]));
      expect(listed, [[1, 0, true], [3, 1, false], [15, 1, false], [20, 16, false], [27, 1, false]], 'the days listed: how many on each, and where to type');

      const at = (n) => there.calendar.days.indexOf(day(n));
      await page.click(`.month-cell[data-dayhead="${at(15)}"]`);
      await page.waitForFunction((i) => {
        const list = document.querySelector('.month-list').getBoundingClientRect();
        return Math.abs(document.querySelector(`.month-list [data-dayhead="${i}"]`).getBoundingClientRect().top - list.top) < 3;
      }, at(15), { timeout: 3000 });
      expect(await page.locator('.month-list .day-field').count(), 1, 'fields to type in');

      // An empty day is there once it is pressed, and what is typed is its.
      await page.click(`.month-cell[data-dayhead="${at(9)}"]`);
      await page.fill(`.month-list [data-dayhead="${at(9)}"] .day-field`, 'Typed on the ninth');
      await page.keyboard.press('Enter');
      const typed = await until((s) => s.calendar.allDay[at(9)].tasks.some((item) => item.title === 'Typed on the ninth'), 'the one typed');
      made.push(typed.calendar.allDay[at(9)].tasks[0].id);

      // A day of the month after is in the month after.
      const outside = there.calendar.days.findIndex((ms) => ms >= months(far, 1));
      if (outside >= 0) {
        await page.click(`.month-cell[data-dayhead="${outside}"]`);
        await until((s) => s.calendar.month === months(far, 1), 'the month of the day pressed');
      }
      await call('calendar', { today: true });
      await until((s) => s.calendar.month === months(start.today, 0), 'this month again');
    });
  } finally {
    for (const id of made) await call('delete', { ids: [id] });
  }
});

check('the title goes to any day, and a date picker to any month', async () => {
  const start = await state();
  const now = new Date(start.today);
  const target = new Date(now.getFullYear() + 2, 4, 18).getTime();
  await inCalendar({ scale: 'week', size: { width: 1180, height: 800 } }, async () => {
    await page.click('.cal-title');
    expect(await page.locator('.menu .menu-item').count(), 0, 'what has its own button is said again in the menu');
    expect(await page.locator('.menu-build .day.within').count(), 7, 'the days on show, marked');
    await page.click('.menu-build .month-name');
    await page.click('.menu-build [data-step="1"]');
    await page.click('.menu-build [data-step="1"]');
    await page.click(`.menu-build [data-month="${new Date(now.getFullYear() + 2, 4, 1).getTime()}"]`);
    await page.click(`.menu-build [data-day="${target}"]`);
    await until((s) => s.calendar.days.includes(target) && s.calendar.days.length === 7, 'the week of the day picked');
    expect(await page.locator('.cal-board .dayhead').count(), 7, 'days drawn');
    ok(!/\d{10}/.test(await page.locator('.cal-board').innerText()), 'numbers that are nobody\'s business under a day');

    // Typed, as ⌘K and the Calendar menu have it.
    await page.evaluate(() => C.command('goToDate'));
    await page.fill('.date-picker .phrase', 'tomorrow');
    await page.keyboard.press('Enter');
    await until((s) => s.calendar.days.includes(new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1).getTime()), 'the week tomorrow is in');
    await page.keyboard.press('Escape');
  });
});

check('a month says what is on each day, and things are ticked, moved and typed there', async () => {
  await inCalendar({ scale: 'month', size: { width: 1180, height: 1500 } }, async () => {
    const before = await state();
    const { days } = before.calendar;
    ok([28, 35, 42].includes(days.length) && new Date(days[0]).getDay() === 1, `${days.length} days from a ${new Date(days[0]).toDateString()}`);
    const today = days.indexOf(before.today);
    const other = nearby(before);
    const shown = await onDay(today);
    for (const title of ['Book the dentist', 'Draft the release notes', 'Ship the web interface']) ok(shown.includes(title), `${title} is not on today: ${JSON.stringify(shown)}`);

    const dentist = task(before, 'Book the dentist');
    await page.click(`[data-dayhead="${today}"] .day-item[data-id="${dentist.id}"] .check`);
    await until((s) => s.calendar.allDay[today].tasks.some((item) => item.id === dentist.id && item.done), 'the one ticked, done and still on its day');
    await undo();

    // A task with an hour keeps it when it changes day; one without gets none.
    const draft = entry(before, 'Draft the release notes');
    await drag(await centre(`.day-item[data-id="${draft.taskID}"]`), await centre(`[data-dayhead="${other}"]`));
    const moved = await until((s) => { const e = entry(s, draft.title); return e && e.day === other; }, 'the release notes on the day they were dropped on');
    ok(sameClock(entry(moved, draft.title).start, draft.start), 'it lost its hour on the way');
    await undo();
    await drag(await centre(`.day-item[data-id="${dentist.id}"]`), await centre(`[data-dayhead="${other}"]`));
    await until((s) => s.calendar.allDay[other].tasks.some((item) => item.id === dentist.id), 'the dentist on that day, with no time');
    await undo();

    // Dropped back where it came from it has not been moved at all.
    const still = data(await state());
    const from = await centre(`.day-item[data-id="${dentist.id}"]`);
    await drag(from, { x: from.x + 8, y: from.y + 60 });
    await page.waitForTimeout(300);
    ok(data(await state()) === still, 'dropping it on its own day changed something');

    await page.click(`[data-dayhead="${other}"] > .rest`);
    await page.keyboard.type('Ring the plumber 3pm');
    await page.keyboard.press('Enter');
    const typed = await until((s) => entry(s, 'Ring the plumber'), 'the task typed onto a day');
    expect(entry(typed, 'Ring the plumber').day, other, 'the day it went to');
    ok(clock(entry(typed, 'Ring the plumber').start).endsWith('@15:00'), 'three o\'clock');
    await page.keyboard.type('thrown away');
    await page.keyboard.press('Escape');
    await page.locator('.day-field').waitFor({ state: 'detached', timeout: 2000 });
    await undo();
    ok(!entry(await state(), 'Ring the plumber'), 'undo left it there');
  });
});

check('a day of a month with more than it has room for lets the rest be reached', async () => {
  await inCalendar({ scale: 'month', size: { width: 1180, height: 640 } }, async () => {
    const s = await state();
    const today = s.calendar.days.indexOf(s.today);
    const shown = await onDay(today);
    await page.click(`[data-dayhead="${today}"] [data-action="allday-more"]`);
    const rest = await page.locator('.menu .menu-item').count();
    expect(shown.length + rest, s.calendar.allDay[today].tasks.length + s.calendar.entries.filter((e) => e.day === today && e.kind === 'block').length, 'what shows and what the menu has');
    await menuItem('Read chapter 4').click();
    await until((now) => now.detail && now.detail.title === 'Read chapter 4', 'the one chosen, opened');
    await closeDetail();
    await page.click(`[data-dayhead="${today}"] .cell-head .num`);
    await until((now) => now.calendar.scale === 'day' && now.calendar.days[0] === s.today, 'the day whose number was pressed');
  });
});

check('a week is every day\'s whole list, and the hours come when asked for', async () => {
  await inCalendar({ scale: SCALE, layout: 'split' }, async () => {
    const s = await state();
    expect(await page.locator('.cal-cols').count(), 0, 'grids before it was asked for');
    const shown = await onDay(D[0]);
    expect(shown.length, s.calendar.allDay[D[0]].tasks.length + s.calendar.entries.filter((e) => e.day === D[0] && e.kind === 'block').length, 'things on today');
    // No title squeezed to a letter a line by the time in front of it.
    const thin = await page.evaluate(() => Array.from(document.querySelectorAll('.cal-board .name')).map((n) => n.getBoundingClientRect().height).filter((h) => h > 16 * 7 + 1).length);
    expect(thin, 0, 'titles more than seven lines tall');
    await page.click('[data-action="cal-hours"]');
    await page.waitForSelector('.cal-cols');
    expect((await onDay(D[0])).length, s.calendar.allDay[D[0]].tasks.length, 'things over the grid, the rest being on it');
    ok(await page.evaluate(() => { const t = document.querySelector('.cal-title .short'); return t.scrollWidth <= t.clientWidth; }), 'the dates in the title are cut off');
    await page.reload();
    await page.waitForSelector('.cal-cols');
  });
});

check('subtasks reorder by dragging, among themselves', async () => {
  const before = await state();
  const parent = task(before, 'Ship the web interface');
  const names = (s) => task(s, parent.title).children.map((child) => child.title);
  const open = parent.children.filter((child) => !child.done);
  ok(open.length >= 2, `only ${open.length} open subtasks to reorder`);
  const first = open[0]; const last = open[open.length - 1];
  const a = await box(row(first.id)); const b = await box(row(last.id));
  await drag({ x: b.x + 120, y: b.y + b.height / 2 }, { x: a.x + 120, y: a.y + 3 });
  const after = await changed(before, 'the order of the subtasks');
  ok(names(after).indexOf(last.title) < names(after).indexOf(first.title), `order is ${JSON.stringify(names(after))}`);
  expect(task(after, parent.title).children.length, parent.children.length, 'how many subtasks it still has');
  await undo();
  expect(names(await state()), names(before), 'after undo');

  // Dropped beside a subtask, a task becomes one of them.
  const joining = task(before, 'Fix the sidebar width jump');
  const j = await box(row(joining.id)); const target = await box(row(first.id));
  await drag({ x: j.x + 120, y: j.y + j.height / 2 }, { x: target.x + 120, y: target.y + target.height - 3 });
  const joined = await changed(before, 'the task moving under the parent');
  ok(names(joined).includes(joining.title), `the parent's subtasks are ${JSON.stringify(names(joined))}`);
  ok(!allTasks(joined).some((item) => item.id === joining.id), 'it is still a task of its own as well');
  await undo();
  const restored = await state();
  expect(names(restored), names(before), 'the subtasks after undo');
  ok(allTasks(restored).some((item) => item.id === joining.id), 'undo did not give the task back its own row');
});

check('shift-arrows give rows back as well as take them', async () => {
  const ids = await page.evaluate(() => C.visibleRowIDs());
  // As a set, in the list's order: the app keeps a selection without one.
  const selected = async (wanted, what) => {
    const want = JSON.stringify(wanted.slice().sort());
    await page.waitForFunction((w) => JSON.stringify(C.ui.selection.slice().sort()) === w, want, { timeout: 2000 })
      .catch(async () => { throw new Error(`${what}: got ${JSON.stringify(await page.evaluate(() => C.ui.selection.map((id) => C.visibleRowIDs().indexOf(id)).sort()))}, wanted rows ${JSON.stringify(wanted.map((id) => ids.indexOf(id)))}`); });
  };
  await page.click(row(ids[0]) + ' .row-title');
  await page.keyboard.press('Shift+ArrowDown');
  await page.keyboard.press('Shift+ArrowDown');
  await selected(ids.slice(0, 3), 'after two ⇧↓');
  await page.keyboard.press('Shift+ArrowUp');
  await selected(ids.slice(0, 2), 'after one ⇧↑');
  await page.keyboard.press('Shift+ArrowUp');
  await page.keyboard.press('Shift+ArrowUp');
  await selected(ids.slice(0, 1), 'back at the row it started from, and no further');
  await page.keyboard.press('Escape');
  await until((s) => s.selection.length === 0, 'the selection clearing');
});

check('a suggestion can be clicked, and a tag that does not exist yet is announced', async () => {
  const field = '[data-role="composer"]';
  await page.click(field);
  await page.keyboard.type('Email the agent #wri');
  await page.waitForSelector('.completion [data-action="pick-completion"]');
  await page.locator('.completion [data-action="pick-completion"]', { hasText: '#writing' }).click();
  expect(await page.inputValue(field), 'Email the agent #writing ', 'the field after clicking a suggestion');
  ok(await page.evaluate((selector) => document.activeElement === document.querySelector(selector), field), 'the click took the caret out of the field');
  await page.keyboard.type('#brandnew');
  await page.waitForFunction(() => (document.querySelector('.completion .creates') || {}).textContent === 'Create #brandnew', null, { timeout: 2000 })
    .catch(async () => { throw new Error(`the notice reads "${await page.textContent('.completion').catch(() => '')}"`); });
  // And from the keyboard, which is how it is mostly done.
  await page.fill(field, '');
  await page.keyboard.type('Finish it @Rea');
  await page.waitForSelector('.completion [data-action="pick-completion"]');
  await page.keyboard.press('Tab');
  expect(await page.inputValue(field), 'Finish it @Reading ', 'the field after Tab on a suggestion');
  await page.fill(field, '');
  await page.keyboard.press('Escape');
});

check('a project is made in the colour picked for it', async () => {
  const before = await state();
  const colour = before.sidebar.palette[3];
  try {
    await page.click('[data-action="new-project"]');
    await page.keyboard.type('Garden');
    await page.click(`.sb-swatches [data-color="${colour}"]`);
    ok(await page.evaluate(() => document.activeElement && document.activeElement.dataset.role === 'sb-edit'), 'picking a colour took the caret out of the name');
    expect(await page.inputValue('[data-role="sb-edit"]'), 'Garden', 'the name after picking a colour');
    await page.keyboard.press('Enter');
    const after = await until((s) => s.sidebar.projects.some((project) => project.name === 'Garden'), 'the project');
    expect(after.sidebar.projects.find((project) => project.name === 'Garden').color.toLowerCase(), colour.toLowerCase(), 'its colour');
  } finally {
    const made = (await state()).sidebar.projects.find((project) => project.name === 'Garden');
    if (made) await call('deleteProject', { id: made.id });
    await call('setSelection', { key: 'smart.today' });
    await until((s) => s.query.selection === 'smart.today' && !s.sidebar.projects.some((project) => project.name === 'Garden'), 'Today again');
  }
});

check('the arrow keys walk the sidebar once it has been pressed', async () => {
  const before = await state();
  const keys = before.sidebar.smart.map((list) => list.key);
  try {
    await page.click(`.sb-item[data-list="${keys[0]}"]`);
    await page.keyboard.press('ArrowDown');
    await until((s) => s.query.selection === keys[1], 'the next list');
    await page.keyboard.press('ArrowDown');
    await until((s) => s.query.selection === keys[2], 'the one after');
    await page.keyboard.press('ArrowUp');
    await page.keyboard.press('ArrowUp');
    await until((s) => s.query.selection === keys[0], 'the first list again');
  } finally {
    await call('setSelection', { key: 'smart.today' });
    await until((s) => s.query.selection === 'smart.today', 'Today again');
    await page.waitForSelector('.row[data-id]');
  }
});

check('⇧⌘S opens the task with the caret on a new subtask, and from a subtask opens its parent', async () => {
  const before = await state();
  const parent = task(before, 'Ship the web interface');
  const child = parent.children.find((item) => !item.done);
  const focused = () => page.evaluate(() => {
    const field = document.activeElement;
    return [field && field.dataset.role, (document.querySelector('.detail') || { dataset: {} }).dataset.id];
  });
  try {
    await page.click(row(child.id) + ' .row-title');
    await page.keyboard.press('Meta+Shift+s');
    await page.waitForFunction(() => document.activeElement && document.activeElement.dataset.role === 'sub-add', null, { timeout: 3000 });
    expect(await focused(), ['sub-add', parent.id], 'where the caret is, and whose panel');
    await page.keyboard.type('Write the release notes');
    await page.keyboard.press('Enter');
    const after = await until((s) => task(s, parent.title).children.length === parent.children.length + 1, 'the new subtask');
    ok(task(after, parent.title).children.some((item) => item.title === 'Write the release notes'), 'it is not under the parent');
    await page.keyboard.press('Escape');
    await undo();
  } finally {
    await closeDetail();
    await call('select', { ids: [] });
    await until((s) => s.selection.length === 0, 'nothing left selected');
  }
});

check('the weekly review says what was done, and each thing that wants deciding can be decided there', async () => {
  const before = await state();
  const late = task(before, 'Renew the domain');
  const week = async (test, what) => { const now = await until((s) => s.review && test(s), what); await settle(now.version); return now; };
  const titles = (s, id) => (s.sections.find((section) => section.id === id) || { items: [] }).items.map((item) => item.title);
  const press = (id, to) => page.click(`${row(id)} [data-action="decide"][data-to="${to}"]`);
  const undone = async (what) => { await call('undo'); await week((s) => titles(s, 'review-past-due').length === 1 && titles(s, 'review-stalled').length === 1, what); };
  const on = (s, day) => s.sections.find((section) => section.date === day).items.map((item) => item.title);
  try {
    await page.click('.sb-item[data-list="smart.review"]');
    let s = await week(() => true, 'the review');
    expect([titles(s, 'review-past-due'), titles(s, 'review-stalled')], [['Renew the domain'], ['Sort the photo library']], 'what wants deciding');
    expect([titles(s, 'review-done'), s.sections[0].items[0].parent], [['List and calendar'], 'Ship the web interface'], 'what was done, and what it was a step of');
    expect(s.sections.filter((section) => section.date).length, 8, 'the days ahead');
    expect(s.sections[2].items[0].quiet, '5 weeks', 'how long it has been quiet');
    const quiet = s.sections[2].items[0];
    expect(await page.locator('[data-action="sort-menu"]').count(), 0, 'a way to rearrange it');

    await press(late.id, 'today');
    s = await week((now) => on(now, now.today).includes('Renew the domain'), 'moved to today');
    expect(titles(s, 'review-past-due'), [], 'still late');
    await undone('late again');

    await press(late.id, 'monday');
    s = await week((now) => !titles(now, 'review-past-due').length, 'moved to Monday');
    const landed = s.sections.find((section) => section.date && section.items.some((item) => item.id === late.id));
    expect(new Date(landed.date).getDay(), 1, 'the day it went to');
    ok(landed.date > s.today, 'Monday to come');
    await undone('late again');

    await press(late.id, 'day');
    await page.waitForSelector('.date-picker');
    await page.fill('.date-picker .phrase', 'tomorrow');
    await page.keyboard.press('Enter');
    await week((now) => on(now, nextDay(now.today)).includes('Renew the domain'), 'the day picked');
    expect(await page.locator('.date-picker').count(), 0, 'the picker, once a day was picked');
    await undone('late again');

    await press(quiet.id, 'keep');
    await week((now) => !titles(now, 'review-stalled').length, 'kept');
    await undone('quiet again');
    await press(quiet.id, 'cancel');
    await week((now) => !titles(now, 'review-stalled').length, 'cancelled');
    await undone('quiet again');

    // On a phone the answers are under the title, and none is off the edge.
    await page.setViewportSize({ width: 390, height: 720 });
    await page.waitForTimeout(400);
    const edge = await page.evaluate(() => Array.from(document.querySelectorAll('.decide .text-btn')).map((node) => node.getBoundingClientRect()).filter((r) => r.left < 0 || r.right > innerWidth).length);
    expect(edge, 0, 'answers off the edge of a phone');
  } finally {
    await page.setViewportSize({ ...WINDOW });
    await call('setSelection', { key: 'smart.today' });
    await call('select', { ids: [] });
    await until((now) => now.query.selection === 'smart.today' && !now.review, 'back on Today');
    await page.waitForTimeout(400);
  }
});

check('what has been half typed is still there after looking away from it', async () => {
  const subject = task(await state(), 'Book the dentist');
  await openDetail(subject.id);
  try {
    for (const role of ['log', 'sub-add', 'composer']) await page.fill(`[data-role="${role}"]`, `half a ${role}`);
    await page.evaluate(() => document.activeElement.blur());
    const before = await state();
    await call('setStatus', { ids: [subject.id], status: 'doing' });
    await changed(before, 'something else changing meanwhile');
    for (const role of ['log', 'sub-add', 'composer']) expect(await page.inputValue(`[data-role="${role}"]`), `half a ${role}`, 'what was typed');
    await undo();
  } finally {
    for (const role of ['log', 'sub-add', 'composer']) await page.fill(`[data-role="${role}"]`, '');
    await page.evaluate(() => document.activeElement.blur());
    await closeDetail();
  }
});

check('⌘K finds a task from a few letters, goes to a list, and does what it is told', async () => {
  const s = await state();
  const subject = task(s, 'Book the dentist');
  const field = '.palette input';
  const hot = () => page.evaluate(() => { const node = document.querySelector('.pal-item.hot .name'); return node && node.textContent; });
  // What is on screen is the answer to fewer letters until the last one is in.
  const meant = (name) => page.waitForFunction((n) => { const node = document.querySelector('.pal-item.hot .name'); return node && node.textContent === n; }, name, { timeout: 3000 })
    .catch(async () => { throw new Error(`what is meant: got ${await hot()}, wanted ${name}`); });
  const names = (title) => page.evaluate((t) => Array.from(document.querySelectorAll(`.pal-results [aria-label="${t}"] .name`)).map((node) => node.textContent), title);
  const shut = async (what) => ok(await page.locator('.palette').count() === 0, what);
  try {
    await page.keyboard.press('Meta+k');
    await page.waitForSelector(field);
    expect(await names('Go to'), ['Today', 'Upcoming', 'Anytime', 'Stalled', 'Weekly Review', 'Logbook'], 'what is offered before anything is typed');

    // Typed and entered without a pause: the return waits for its own answer.
    await page.keyboard.type('dent');
    await page.keyboard.press('Enter');
    await until((now) => now.detail && now.detail.id === subject.id, 'the task found');
    await shut('it stayed up after a choice');
    await closeDetail();

    // From a field, and back to it.
    await page.click('[data-role="composer"]');
    await page.keyboard.type('half a thought');
    await page.keyboard.press('Meta+f');
    await page.waitForSelector(field);
    await page.keyboard.type('no such thing');
    await page.waitForSelector('.pal-none');
    await page.keyboard.press('Escape');
    await shut('Escape left it up');
    expect(await page.evaluate(() => [document.activeElement.dataset.role, document.activeElement.value]), ['composer', 'half a thought'], 'where the caret went back to');
    await page.keyboard.press('Meta+a');
    await page.keyboard.press('Backspace');
    await page.evaluate(() => document.activeElement.blur());

    // A list, and the arrows.
    await page.click('.sidebar [data-action="search"]');
    await page.waitForSelector(field);
    await page.keyboard.press('ArrowDown');
    expect(await hot(), 'Upcoming', 'one down');
    await page.keyboard.press('ArrowUp');
    await page.keyboard.press('ArrowUp');
    ok(await hot() !== 'Today', 'up from the first did not go round to the last');
    await page.keyboard.type('anyt');
    await meant('Anytime');
    await page.keyboard.press('Enter');
    await until((now) => now.query.selection === 'smart.anytime', 'the list gone to');

    // Something to do.
    await page.keyboard.press('Meta+k');
    await page.waitForSelector(field);
    await page.keyboard.type('only list');
    await meant('Show Only the List');
    await page.keyboard.press('Enter');
    await until((now) => now.ui.layout === 'list', 'the layout asked for');

    // Return while a word is being composed is the input method's.
    await page.keyboard.press('Meta+k');
    await page.waitForSelector(field);
    await page.keyboard.type('dentist');
    await page.evaluate(() => document.querySelector('.palette input').dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', isComposing: true, bubbles: true, cancelable: true })));
    ok(await page.locator('.palette').count() === 1, 'it took a return meant for the input method');
    await page.mouse.click(10, 500);
    await shut('a press elsewhere left it up');

    // On a phone: as wide as it, and everything in it.
    await page.setViewportSize({ width: 390, height: 720 });
    await page.waitForTimeout(350);
    await page.click('.pane.list [data-action="toggle-sidebar"]');
    await page.waitForTimeout(350);
    await page.click('.sidebar [data-action="search"]');
    await page.waitForSelector(field);
    await page.keyboard.type('the');
    await page.waitForFunction(() => document.querySelector('.pal-results [aria-label="Tasks"]'));
    const wide = await box('.palette');
    ok(wide.x >= 0 && wide.x + wide.width <= 390 && wide.width > 360, `its width on a phone: ${JSON.stringify(wide)}`);
    expect(await page.evaluate(() => Array.from(document.querySelectorAll('.pal-item > *')).filter((node) => node.getBoundingClientRect().right > 383).length), 0, 'cut off on a phone');
    await page.keyboard.press('Escape');
  } finally {
    await page.keyboard.press('Escape');
    await page.setViewportSize({ ...WINDOW });
    await call('setLayout', { value: 'split' });
    await call('setSelection', { key: 'smart.today' });
    await closeDetail();
    await call('select', { ids: [] });
    await until((now) => now.ui.layout === 'split' && now.query.selection === 'smart.today' && !now.detail, 'the window as it was');
    await page.waitForTimeout(400);
  }
});

check('the page takes the system\'s accent colour and its clock', async () => {
  const s = await state();
  ok(/^#[0-9A-F]{6}$/.test(s.prefs.accent), `the accent arrived as ${s.prefs.accent}`);
  const drawn = await page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--accent').trim());
  expect(drawn.toLowerCase(), s.prefs.accent.toLowerCase(), 'the accent the page is drawing with');
  const noon = await page.evaluate(() => C.time(new Date(2026, 0, 1, 15, 5).getTime()));
  expect(noon, s.prefs.hour12 ? '3:05 PM' : '15:05', 'five past three, as the page writes it');
});

// ---- Run -------------------------------------------------------------------

const browser = await webkit.launch();
const context = await browser.newContext({ viewport: { ...WINDOW }, deviceScaleFactor: 2, colorScheme: process.env.CADENCE_SCHEME || 'light' });
if (cookie) {
  const [name, value] = cookie.split(/=(.*)/s);
  await context.addCookies([{ name, value, url: base, httpOnly: true, sameSite: 'Strict' }]);
}
page = await context.newPage();
const errors = [];
page.on('pageerror', (error) => errors.push(String(error)));
page.on('console', (message) => { if (message.type() === 'error') errors.push(message.text()); });

// The same starting point every time, whatever the last run left.
await call('setSelection', { key: 'smart.today' });
await call('setLayout', { value: 'split' });
await call('setSidebar', { value: true });
await call('calendar', { scale: 'week' });
await call('calendar', { today: true });
{
  const s = await until((now) => now.calendar.scale === 'week' && now.calendar.days.includes(now.today), 'this week on the grid');
  const today = s.calendar.days.indexOf(s.today);
  if (today + 2 < s.calendar.days.length) {
    D = [today, today + 1, today + 2];
  } else {
    SCALE = 'threeDay';
    D = [0, 1, 2];
    await call('calendar', { scale: SCALE });
    await call('calendar', { today: true });
    await until((now) => now.calendar.days.length === 3 && now.calendar.days[0] === now.today, 'three days from today');
  }
  // The made-up tasks are dated from the day they were made. On any other
  // day every check that looks for "today at two" would fail for a reason
  // that has nothing to do with the page.
  const release = (now) => now.calendar.entries.find((item) => item.kind === 'block' && item.title === 'Draft the release notes');
  // The days are drawn a moment before what is on them, on a copy just started.
  const anchor = release(await until(release, 'the made-up tasks').catch(() => state()));
  if (!anchor || anchor.day !== D[0] || clock(anchor.start) !== at(0, '10:00')) {
    console.error('The scratch tasks are not as they were made today — a day has passed, or a failed run left them moved.\nStart over with:  scripts/web-dev.sh --reseed');
    process.exit(2);
  }
}
await page.goto(base + '/');
await page.waitForSelector('.row[data-id]');
// Most of what is dragged here is dragged onto the hours, which are put away
// until somebody asks for them.
await page.evaluate(() => { if (!C.ui.hours) C.actions['cal-hours'](); });
await page.waitForSelector('.cal-cols');
await page.waitForTimeout(300);

let failed = 0;
for (const { name, body } of checks) {
  if (only.length && !only.some((word) => name.includes(word))) continue;
  const started = await state();
  try {
    await body();
    results.push(`  ok    ${name}`);
  } catch (error) {
    failed += 1;
    results.push(`  FAIL  ${name}\n          ${String(error.message || error).split('\n')[0]}`);
    if (shots) await page.screenshot({ path: `${shots}/fail-${failed}.png` }).catch(() => {});
    // Leave nothing held, open or half-dragged for the next check.
    await page.mouse.up().catch(() => {});
    await page.keyboard.press('Escape').catch(() => {});
    await page.keyboard.press('Escape').catch(() => {});
  }
  // The next check starts from what this one left, so it starts only once
  // the app has stopped changing and the page has drawn where it stopped.
  let ended = await state();
  for (let i = 0; i < 20 && ended.version !== started.version; i += 1) {
    await page.waitForTimeout(80);
    const again = await state();
    if (again.version === ended.version) break;
    ended = again;
  }
  await settle(ended.version).catch(() => {});
}

if (errors.length) { failed += 1; results.push('  FAIL  the page logged errors:\n          ' + [...new Set(errors)].join('\n          ')); }
console.log(results.join('\n'));
console.log(failed ? `\n${failed} failed` : `\nall ${results.length} passed`);
await browser.close();
process.exit(failed ? 1 : 0);
