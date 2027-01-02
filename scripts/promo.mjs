// The demo film, a frame at a time. Run by scripts/promo.sh.
//
// A stage page holds the real Cadence in a frame, drawn as a window, and later
// another the width of a phone. Each frame is a photograph: animations are
// stopped as they start and moved on a thirtieth of a second between pictures,
// so that it is smooth however long a picture takes.
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';

const lang = process.env.CADENCE_LANG, out = process.env.CADENCE_OUT, base = process.env.CADENCE_WEB_URL;
const cadence = (...args) => execFileSync(process.env.CADENCE_BIN, args, { encoding: 'utf8' }).trim();
const words = {
  en: {
    web: 'Website', home: 'Home', club: 'Book club', run: 'Marathon', design: 'design', writing: 'writing', people: 'people',
    copy: 'Write the pricing copy', photos: 'Review the photos', tap: 'Fix the kitchen tap', reply: 'Reply to the photographer',
    shoes: 'Order new running shoes', book: 'Pick the next book', lunch: 'Lunch with Ana', long: 'Long run, 16 km', meet: 'Book club at Sam’s',
    plan: 'Plan the week', notes: 'Pick six for the homepage.\nThe one by the window needs to be brighter.', subs: ['Pick the six', 'Ask for the originals'],
    open: 'Your tasks and your calendar, in one window', drag: 'Drag a task onto a day to give it a time', card: 'Press it for the notes, subtasks and timer',
    ai: 'Or ask the AI you already use', phone: 'The same tasks on your phone, with no account', end: 'Free and open source, for macOS',
    who: 'your AI agent', ask: 'Find 90 minutes for the pricing copy tomorrow, not in the evening', done: 'Done. It’s on your calendar.',
  },
  zh: {
    web: '网站', home: '家里', club: '读书会', run: '马拉松', design: '设计', writing: '写作', people: '朋友',
    copy: '写定价页文案', photos: '挑首页照片', tap: '修厨房水龙头', reply: '回复摄影师',
    shoes: '买新跑鞋', book: '选下一本书', lunch: '和小安吃午饭', long: '长跑 16 公里', meet: '读书会',
    plan: '安排这一周', notes: '首页要用六张。\n窗边那张需要调亮一点。', subs: ['选出六张', '要原图'],
    open: '任务和日历，放在一个窗口里', drag: '把任务拖到某一天，就排好了时间', card: '点一下，看备注、子任务和计时',
    ai: '也可以交给你在用的 AI', phone: '手机上也是同一份，不用注册账号', end: '免费开源的 macOS 应用',
    who: '你的 AI', ask: '明天帮我找 90 分钟写定价页文案，不要晚上', done: '排好了，已经在日历上。',
  },
}[lang];

if (process.argv[2] === 'seed') {
  const add = (title, ...options) => JSON.parse(cadence('task', 'add', '--raw', title, ...options, '--json')).task.id;
  for (const [name, color] of [[words.web, '#5E9EFF'], [words.home, '#34C759'], [words.club, '#BF5AF2'], [words.run, '#FF9F0A']]) {
    cadence('project', 'add', name, '--color', color);
  }
  add(words.copy, '--project', words.web, '--tag', words.writing, '--priority', 'high', '--estimate', '90m', '--due', 'today');
  add(words.tap, '--project', words.home, '--estimate', '45m', '--due', 'today');
  add(words.reply, '--project', words.web, '--estimate', '15m', '--due', 'today');
  add(words.shoes, '--project', words.run, '--due', 'today');
  add(words.book, '--project', words.club, '--tag', words.people, '--due', 'today');
  add(words.plan, '--at', 'today 9:00', '--estimate', '1h', '--status', 'done');
  const photos = add(words.photos, '--project', words.web, '--tag', words.design, '--at', 'tomorrow 9:00', '--estimate', '1h30', '--notes', words.notes);
  add(words.subs[0], '--parent', photos, '--status', 'done');
  add(words.subs[1], '--parent', photos);
  add(words.lunch, '--tag', words.people, '--at', 'tomorrow 12:30', '--estimate', '1h');
  const after = new Date(); after.setDate(after.getDate() + 2);
  const day = `${after.getFullYear()}-${String(after.getMonth() + 1).padStart(2, '0')}-${String(after.getDate()).padStart(2, '0')}`;
  add(words.long, '--project', words.run, '--at', `${day} 09:00`, '--estimate', '2h');
  add(words.meet, '--project', words.club, '--at', `${day} 14:00`, '--estimate', '2h');
  process.exit(0);
}

const { webkit } = createRequire(process.env.CADENCE_PW + '/x.js')('playwright');
const call = async (action, args = {}) => {
  const reply = await (await fetch(base + '/api/call', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action, args }) })).json();
  if (!reply.ok) throw new Error(`${action}: ${reply.error}`);
};
const state = async () => (await fetch(base + '/api/state')).json();
const icon = readdirSync(process.env.CADENCE_ICON).filter((name) => name.endsWith('.png'))
  .map((name) => readFileSync(`${process.env.CADENCE_ICON}/${name}`)).sort((a, b) => b.length - a.length)[0].toString('base64');

const stage = `<!doctype html><meta charset="utf-8"><style>
  * { box-sizing: border-box; }
  body { margin: 0; width: 1200px; height: 800px; overflow: hidden; background: #4f5fd9; font-family: -apple-system, "PingFang SC", sans-serif; cursor: none; }
  #caption { pointer-events: none; position: absolute; top: 24px; left: 0; right: 0; text-align: center; color: #fff; font-size: 31px; font-weight: 650; letter-spacing: -0.2px; transition: opacity .25s; }
  .window { position: absolute; overflow: hidden; background: #fff; box-shadow: 0 0 0 1px rgba(0,0,0,.18), 0 24px 60px rgba(10,15,70,.4); }
  #mac { left: 50px; top: 88px; width: 1100px; height: 676px; border-radius: 13px; transition: opacity .3s; }
  iframe { border: 0; display: block; }
  #mac iframe { width: 1100px; height: 676px; }
  .lights { position: absolute; left: 20px; top: 20px; display: flex; gap: 8px; }
  .lights i { width: 12px; height: 12px; border-radius: 50%; }
  #phone { right: 76px; top: 128px; width: 302px; height: 626px; border-radius: 42px; border: 8px solid #17171a; transform: translateY(740px); transition: transform .55s cubic-bezier(.2,.8,.2,1); }
  #phone.in { transform: none; }
  #phone iframe { width: 390px; height: 832px; transform: scale(.7334); transform-origin: 0 0; }
  #term { left: 26px; bottom: 22px; width: 590px; height: 300px; border-radius: 12px; background: #1b1c22; color: #e8e8ee; opacity: 0; transform: translateY(30px); transition: opacity .25s, transform .35s cubic-bezier(.2,.8,.2,1); font: 14.5px/1.5 ui-monospace, "SF Mono", Menlo, "PingFang SC", monospace; }
  #term.in { opacity: 1; transform: none; }
  #term header { padding: 9px 16px; font: 600 13px -apple-system, "PingFang SC"; color: #9a9aa6; border-bottom: 1px solid #2c2d35; }
  #term pre { margin: 0; padding: 12px 16px; font: inherit; white-space: pre-wrap; overflow-wrap: anywhere; }
  #term .you { color: #fff; font-weight: 600; } #term .cmd { color: #8fb4ff; } #term .out { color: #a9a9b6; } #term .ok { color: #6fdc8c; }
  #end { pointer-events: none; position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center; color: #fff; opacity: 0; transition: opacity .35s; }
  #end.in { opacity: 1; } #end img { width: 168px; } #end b { font-size: 54px; margin-top: 10px; } #end p { font-size: 27px; margin: 8px 0 22px; } #end code { font: 500 21px ui-monospace, Menlo; opacity: .85; }
  #cursor { position: absolute; left: 0; top: 0; width: 25px; z-index: 9; filter: drop-shadow(0 1px 2px rgba(0,0,0,.35)); pointer-events: none; }
</style>
<div id="caption"></div>
<div id="mac" class="window"><iframe src="/"></iframe><div class="lights"><i style="background:#ff5f57"></i><i style="background:#febc2e"></i><i style="background:#28c840"></i></div></div>
<div id="term" class="window"><header>${words.who}</header><pre></pre></div>
<div id="phone" class="window"></div>
<div id="end"><img src="data:image/png;base64,${icon}"><b>Cadence</b><p>${words.end}</p><code>github.com/okxiaochen/Cadence</code></div>
<svg id="cursor" viewBox="0 0 24 24"><path d="M4 2v17l4.3-4.1 2.8 6.4 3-1.3-2.8-6.3H17z" fill="#111" stroke="#fff" stroke-width="1.5"/></svg>`;

const browser = await webkit.launch();
const context = await browser.newContext({ viewport: { width: 1200, height: 800 }, deviceScaleFactor: 1.5, bypassCSP: true, locale: 'en-US', colorScheme: 'light' });
const page = await context.newPage();
page.setDefaultTimeout(8000);
page.on('pageerror', (error) => console.error('page:', error.message));
// The app refuses to be framed by anybody, and this is the one place it is.
await page.route((url) => ['/', '/stage'].includes(url.pathname), async (route) => {
  if (new URL(route.request().url()).pathname === '/stage') return route.fulfill({ contentType: 'text/html', body: stage });
  const reply = await route.fetch();
  const headers = reply.headers();
  delete headers['x-frame-options']; delete headers['content-security-policy']; delete headers['content-length'];
  return route.fulfill({ status: 200, headers, body: await reply.text() });
});
await context.addInitScript(() => {
  const held = new Map();
  const hold = () => {
    for (const one of document.getAnimations()) if (!held.has(one)) { one.pause(); one.currentTime = 0; held.set(one, 0); }
  };
  for (const kind of ['transitionrun', 'animationstart']) document.addEventListener(kind, hold, true);
  // A thirtieth of a second further on. Says whether anything is still moving.
  window.__step = () => {
    hold();
    for (const [one, at] of held) {
      const end = one.effect.getComputedTiming().endTime;
      if (one.playState === 'idle' || one.playState === 'finished') { held.delete(one); continue; }
      if (at + 33.4 >= end) { one.finish(); held.delete(one); } else { one.currentTime = at + 33.4; held.set(one, at + 33.4); }
    }
    return held.size;
  };
});

// ---- Filming ---------------------------------------------------------------

const film = [];
async function shoot() {
  let moving = 0;
  for (const frame of page.frames()) moving += await frame.evaluate(() => (window.__step ? window.__step() : 0)).catch(() => 0);
  const name = `${String(film.length).padStart(5, '0')}.png`;
  await page.screenshot({ path: `${out}/${name}`, animations: 'allow' });
  film.push([name, 1]);
  return moving;
}
// For so many seconds: a picture for as long as something moves, and then the
// last of them held.
async function wait(seconds) {
  let left = Math.round(seconds * 30);
  for (let quiet = 0; left > 0 && quiet < 3; left -= 1) quiet = (await shoot()) ? 0 : quiet + 1;
  if (left > 0) film[film.length - 1][1] += left;
}
const on = (body, arg) => page.evaluate(body, arg);
let pointer = { x: 760, y: 560 };
async function place(x, y) {
  pointer = { x, y };
  await page.mouse.move(x, y);
  await on(({ x, y }) => { document.getElementById('cursor').style.transform = `translate(${x - 4}px,${y - 2}px)`; }, pointer);
}
async function glide(to, seconds = 0.7) {
  const from = pointer, steps = Math.round(seconds * 30);
  for (let i = 1; i <= steps; i += 1) {
    const t = i / steps, ease = t < 0.5 ? 4 * t ** 3 : 1 - (2 - 2 * t) ** 3 / 2;
    await place(from.x + (to.x - from.x) * ease, from.y + (to.y - from.y) * ease);
    await shoot();
  }
}
async function caption(text) {
  await on(() => { document.getElementById('caption').style.opacity = 0; });
  await wait(0.27);
  await on((text) => { const node = document.getElementById('caption'); node.textContent = text; node.style.opacity = 1; }, text);
}
const middle = async (locator) => { const b = await locator.boundingBox(); return { x: b.x + b.width / 2, y: b.y + b.height / 2 }; };
async function until(test, what) {
  for (let i = 0; i < 100; i += 1) { const now = await state(); if (test(now)) return now; await new Promise((r) => setTimeout(r, 50)); }
  throw new Error('never happened: ' + what);
}

// ---- The film --------------------------------------------------------------

await call('setLayout', { value: 'split' });
await call('setSidebar', { value: false });
await call('calendar', { scale: 'threeDay' });
await call('setHours', { value: true });
await call('setHourHeight', { value: 47 });
await call('setSizes', { sizes: { sidebar: 216, list: 400 } });
await until((s) => !s.ui.sidebar && s.calendar.scale === 'threeDay', 'the arrangement');
await page.goto(base + '/stage');
const mac = page.frames().find((frame) => frame !== page.mainFrame());
await mac.waitForSelector('.row[data-id]');
await mac.addStyleTag({ content: '.cal-banner { display: none !important; } * { cursor: none !important; }' });
await mac.evaluate(() => { const node = document.querySelector('.cal-scroll'); node.scrollTop = 8 * C.hourHeight() + 30; });
await page.waitForTimeout(700);
while (await on(() => window.__step()) + await mac.evaluate(() => window.__step())) { /* settled before it starts */ }
await place(760, 560);
await on((text) => { document.getElementById('caption').textContent = text; }, words.open);
await wait(2.2);

// A task, onto tomorrow.
await caption(words.drag);
const row = mac.locator('.row[data-id]', { hasText: words.tap });
const held = await row.boundingBox();
await glide({ x: held.x + 120, y: held.y + 16 }, 0.8);
await page.mouse.down();
const landing = await (async () => {
  const cols = await mac.locator('.cal-cols').boundingBox();
  const hour = await mac.evaluate(() => C.hourHeight());
  return { x: cols.x + cols.width / 2, y: cols.y + 14.5 * hour + 2 };
})();
await glide(landing, 1.3);
await wait(0.35);
await page.mouse.up();
await until((s) => s.calendar.entries.some((entry) => entry.title === words.tap), 'the block');
await page.waitForTimeout(250);
await wait(1);

// One of them, opened.
await caption(words.card);
await glide(await middle(mac.locator('.entry.block', { hasText: words.photos })), 0.7);
await page.mouse.down(); await page.mouse.up();
await mac.waitForSelector('.detail-open .detail-title');
await wait(2.6);
await page.keyboard.press('Escape');
await until((s) => !s.detail, 'the card closing');
await page.waitForTimeout(150);
await wait(0.3);

// An agent, with the command. What it prints is what it printed.
await caption(words.ai);
await on(() => document.getElementById('term').classList.add('in'));
await wait(0.6);
const line = (kind, text) => on(({ kind, text }) => {
  const node = document.createElement('div'); node.className = kind;
  // Broken between arguments and never inside one.
  if (kind === 'cmd') for (const part of text.match(/"[^"]*"|--\S+|\S+/g)) { const one = document.createElement('span'); one.textContent = part; one.style.whiteSpace = 'nowrap'; node.append(one, ' '); }
  else node.textContent = text;
  document.querySelector('#term pre').append(node);
}, { kind, text });
await line('you', '› ');
const letters = [...words.ask], stride = lang === 'zh' ? 1 : 2;
for (let i = stride; i < letters.length + stride; i += stride) {
  await on((text) => { document.querySelector('#term pre').lastChild.textContent = text; }, '› ' + letters.slice(0, i).join(''));
  await shoot();
}
await wait(0.6);
const copy = (await state()).sections.flatMap((section) => section.items).find((item) => item.title === words.copy).id;
const ask = ['free', '--minutes', '90m', '--from', 'tomorrow', '--to', 'tomorrow 18:00', '--not-before', '9am', '--not-after', '6pm', '--limit', '2'];
const say = (args) => '$ cadence ' + args.map((arg) => (arg.includes(' ') ? `"${arg}"` : arg)).join(' ');
await line('cmd', say(ask));
await wait(0.35);
const openings = cadence(...ask);
if (!openings) throw new Error('no free time in the demo');
await line('out', openings);
await wait(1);
const start = openings.match(/(\d\d:\d\d)–/)[1];
const book = ['block', 'add', copy.slice(0, 8), '--at', `tomorrow ${start}`, '--duration', '90m'];
await line('cmd', say(book));
await wait(0.35);
cadence(...book);
await until((s) => s.calendar.entries.some((entry) => entry.title === words.copy), 'the window hearing of it');
await page.waitForTimeout(250);
await line('ok', words.done);
await wait(3);

// The phone.
await on(() => document.getElementById('term').classList.remove('in'));
await on(() => { const frame = document.createElement('iframe'); frame.src = '/'; document.getElementById('phone').append(frame); });
await page.waitForTimeout(900);
const phone = page.frames()[page.frames().length - 1];
await phone.waitForSelector('.phone .row[data-id]');
await phone.addStyleTag({ content: '* { cursor: none !important; }' });
await caption(words.phone);
await on(() => document.getElementById('phone').classList.add('in'));
await wait(1);
await glide(await middle(phone.locator('.row[data-id]', { hasText: words.reply }).locator('.check')), 0.8);
await page.mouse.down(); await page.mouse.up();
await page.waitForTimeout(350);
await wait(1.8);

await on(() => {
  for (const id of ['caption', 'mac', 'phone']) document.getElementById(id).style.opacity = 0;
  document.getElementById('phone').style.transition = 'opacity .3s';
  document.getElementById('cursor').style.display = 'none';
  document.getElementById('end').classList.add('in');
});
await wait(2.6);

writeFileSync(`${out}/frames.txt`, film.map((one) => one.join(' ')).join('\n') + '\n');
console.log(`${lang}: ${film.length} pictures, ${(film.reduce((sum, one) => sum + one[1], 0) / 30).toFixed(1)} s`);
await browser.close();
