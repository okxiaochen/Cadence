// The page's foundations: talking to the app, turning state into DOM, and the
// small helpers everything else leans on.
//
// There is no framework and no build step. `render` produces HTML from
// (state, ui) and `morph` reconciles the live DOM against it, so a focused
// input, a scroll position and a running CSS transition all survive a redraw.

const C = window.C = {
  state: null,
  // What the page knows that the app does not need to: hover, open menus,
  // a drag in flight. Layout and sizes are mirrored to the app so they persist.
  ui: {
    layout: 'split',
    sidebar: true,
    hours: false,        // whether a week shows the hours under its days
    sizes: { sidebar: 216, list: 380 },
    fullscreen: false,
    selection: [],
    anchor: null,
    selectedBlock: null,
    unusedTags: false,
    editing: null,       // {kind:'project'|'tag', id|null, name, color}
    sectionAdd: null,    // section id whose inline add field is open
    adopted: false,
  },
  inApp: !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.cadence),
};

// A page opened on another device. The Mac's window and a browser on the Mac
// are one desk and share how it is arranged; an iPad is a different screen,
// and switching it to the calendar must not rearrange the window at home. So
// layout, sidebar and widths are kept here, on the device, and the app is
// neither told nor asked.
C.remote = !C.inApp && !['127.0.0.1', 'localhost', '[::1]'].includes(location.hostname);
const KEPT = 'cadenceArrangement';

// A screen one thing wide: a phone, or an iPad sharing its screen. There is
// no list beside a calendar on it, the sidebar comes out over the content and
// a task opens over all of it (`.phone`, app.css). Never the app's window,
// which has buttons of its own in the corner and is not held in a hand.
C.phone = () => !C.inApp && innerWidth < 560;
document.documentElement.classList.toggle('remote', C.remote);
if (C.remote) {
  try {
    const kept = JSON.parse(localStorage.getItem(KEPT) || '{}');
    if (['list', 'split', 'calendar'].includes(kept.layout)) C.ui.layout = kept.layout;
    if (typeof kept.sidebar === 'boolean') C.ui.sidebar = kept.sidebar;
    if (kept.scale) C.ui.scale = kept.scale;
    if (typeof kept.hours === 'boolean') C.ui.hours = kept.hours;
    Object.assign(C.ui.sizes, kept.sizes || {});
  } catch (_) { /* private browsing, or nothing kept yet */ }
}

// Whether the keyboard is an Apple one.
C.mac = C.inApp || /Mac|iPhone|iPad/.test(navigator.platform || '');

// Opened from a Home Screen icon rather than in a browser's tab. Said on the
// root before anything is drawn: the status bar's edge is decided early, and
// not looked at again once the page has been touched (`#top-edge`, app.css).
C.standalone = !C.inApp && (navigator.standalone === true || matchMedia('(display-mode: standalone)').matches);
document.documentElement.classList.toggle('standalone', C.standalone);

// "Add to Home Screen" on iOS makes what is, to cookies, a different browser:
// the icon would open on the page that asks for a code. So this device — which
// is already in — asks the Mac for a code it may hand on once, and offers it
// through the manifest the icon is made from. Not in the app's own window,
// not on the Mac, and not from an icon, which has nothing further to make.
C.offerHomeScreen = async function () {
  // An icon opens on the address it was made with, code and all, every time;
  // once it is in, that lands here with the spent code still showing.
  if (location.hash) history.replaceState(null, '', location.pathname);
  if (!C.remote || C.standalone || document.querySelector('link[rel="manifest"]')) return;
  try {
    const { code } = await (await fetch('/api/handoff', { method: 'POST' })).json();
    if (!code) return;
    const link = document.createElement('link');
    link.rel = 'manifest';
    link.href = '/manifest.webmanifest?h=' + encodeURIComponent(code);
    document.head.appendChild(link);
  } catch (_) { /* the icon will ask for a code, as it always did */ }
};

// Where an arrangement is remembered: by the app for its own window, on the
// device for anything else.
C.keepArrangement = function (action, args) {
  if (!C.remote) return C.call(action, args).catch(() => {});
  try {
    localStorage.setItem(KEPT, JSON.stringify({ layout: C.ui.layout, sidebar: C.ui.sidebar, sizes: C.ui.sizes, scale: C.ui.scale, hours: C.ui.hours }));
  } catch (_) { /* it lasts until the page is closed, then */ }
};

// ---- Talking to the app ---------------------------------------------------

let sending = Promise.resolve();
C.call = async function (action, args = {}) {
  let reply;
  try {
    if (C.inApp) {
      reply = JSON.parse(await window.webkit.messageHandlers.cadence.postMessage({ action, args }));
    } else {
      // One at a time, in the order they were asked for. Two requests on two
      // connections can arrive either way round, and "go to this list, then
      // that one" filed backwards ends on the wrong list. The app's own
      // window has no such trouble: its messages are a queue already.
      const send = () => fetch('/api/call', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action, args }),
      }).then((response) => (unknownDevice(response), response.json()));
      const turn = sending.then(send, send);
      sending = turn.catch(() => {});
      reply = await turn;
      C.pull();
    }
  } catch (error) {
    C.toast('Cadence did not answer. ' + (error && error.message ? error.message : ''));
    throw error;
  }
  if (!reply.ok) {
    C.toast(reply.error);
    throw new Error(reply.error);
  }
  return reply.result;
};

// The Mac has taken this device off its list, or never had it on.
function unknownDevice(response) {
  if (response.status === 401) location.replace('/pair');
}

// The browser has nobody to push to it, so it asks.
C.pull = async function () {
  if (C.inApp) return;
  try {
    const response = await fetch('/api/version');
    unknownDevice(response);
    const { version } = await response.json();
    if (!C.state || version !== C.state.version) {
      C.receive(await (await fetch('/api/state')).json());
    }
  } catch (_) { /* the app is restarting; the next tick tries again */ }
};

// And then it waits to be told. The question carries the version the page
// already has, and the app holds its answer until there is a newer one — so
// a change made on the Mac is on an iPad as soon as it is made, for one
// request instead of four a second across a network. A page nobody is
// looking at stops asking, and asks the moment it is looked at again.
C.listen = async function () {
  const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  for (;;) {
    if (document.hidden) {
      await new Promise((resolve) => document.addEventListener('visibilitychange', resolve, { once: true }));
      continue;
    }
    try {
      const response = await fetch('/api/version?after=' + (C.state ? C.state.version : -1));
      unknownDevice(response);
      const { version } = await response.json();
      if (!C.state || version !== C.state.version) {
        C.receive(await (await fetch('/api/state')).json());
      }
    } catch (_) {
      // The app is restarting, or the device was asleep with the question
      // still open.
      await pause(1000);
    }
  }
};

C.receive = function (state) {
  C.state = state;
  const ui = C.ui;
  C.adoptSystem(state.prefs);
  // Layout and sidebar can be changed from the View menu, so the app's word
  // is final on those. Sizes are only ever changed here, so they are taken
  // once and then owned by the page. Another device keeps all three itself.
  if (!C.remote) {
    ui.layout = state.ui.layout;
    ui.sidebar = state.ui.sidebar;
    ui.hours = state.ui.hours;
    if (!ui.adopted) {
      ui.adopted = true;
      Object.assign(ui.sizes, state.ui.sizes || {});
    }
  }
  // How many days the calendar shows is this device's too, where it has a view
  // of its own to say it of — a server's. Said once, when the page opens, to
  // a view that may have been made anew.
  if (state.own && !ui.scaled) {
    ui.scaled = true;
    if (ui.scale && ui.scale !== state.calendar.scale) C.call('calendar', { scale: ui.scale }).catch(() => {});
  }
  // A selection made here is on screen before the app has heard of it; an
  // older state arriving in between must not put the previous one back. So
  // what was asked for stands until the app agrees or a second has gone by.
  // And when the app does agree, the page's own copy is kept: the app holds a
  // set, and the order rows were picked in is only known here.
  const sameSet = (a, b) => a.length === b.length && a.every((id) => b.includes(id));
  const asked = C.askedSelection;
  if (asked && Date.now() < asked.until && !sameSet(state.selection, asked.ids)) {
    // Not yet.
  } else {
    C.askedSelection = null;
    if (!sameSet(state.selection, ui.selection)) ui.selection = state.selection.slice();
  }
  ui.selectedBlock = state.selectedBlock || null;
  if (C.onState) C.onState();
  C.render();
};

// What the system decides and the page follows: the accent colour, the clock,
// and whether the window behind the page is a blur of the desktop.
let adopted = '';
C.adoptSystem = function (prefs) {
  const signature = [prefs.accent, prefs.hour12, prefs.translucent].join('|');
  if (signature === adopted) return;
  adopted = signature;
  const root = document.documentElement;
  if (prefs.accent) root.style.setProperty('--accent', prefs.accent);
  // Only the app's window has anything behind the page to show through.
  root.classList.toggle('translucent', !!prefs.translucent && C.inApp);
  buildFormats(prefs.hour12);
};

C.setChrome = function (chrome) {
  C.ui.fullscreen = !!chrome.fullscreen;
  C.invalidate();
};

let sizesTimer = null;
C.saveSizes = function () {
  clearTimeout(sizesTimer);
  sizesTimer = setTimeout(() => C.keepArrangement('setSizes', { sizes: C.ui.sizes }), 250);
};

// ---- Rendering ------------------------------------------------------------

let frame = 0;
C.invalidate = function () {
  if (frame) return;
  frame = requestAnimationFrame(() => { frame = 0; C.render(); });
};

C.esc = function (value) {
  return String(value == null ? '' : value)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
};

// Reconciles `target`'s children against `html`.
//
// Children carrying `data-key` are matched by key and moved; the rest are
// matched by position and tag. A node that survives keeps its identity, which
// is the whole point: the text field being typed into is not replaced by an
// identical one with the caret at the start.
C.morph = function (target, html) {
  const template = document.createElement('template');
  template.innerHTML = html;
  morphChildren(target, template.content);
};

function morphChildren(live, next) {
  const keyed = new Map();
  for (const child of live.children) {
    const key = child.getAttribute('data-key');
    if (key) keyed.set(key, child);
  }

  // Keyed children that are not coming back go first. Left until the end
  // they sit in front of the ones that stay, and those would have to be moved
  // past them — which, for a node with the caret in it, is losing the caret.
  const coming = new Set();
  for (const fresh of next.children) {
    const key = fresh.getAttribute('data-key');
    if (key) coming.add(key);
  }
  for (const [key, child] of keyed) {
    if (!coming.has(key)) { keyed.delete(key); live.removeChild(child); }
  }

  let cursor = live.firstChild;
  for (const fresh of Array.from(next.childNodes)) {
    let match = null;
    const key = fresh.nodeType === 1 ? fresh.getAttribute('data-key') : null;
    if (key) {
      const found = keyed.get(key);
      if (found && found.nodeName === fresh.nodeName) { match = found; keyed.delete(key); }
    } else {
      // Skip past keyed nodes: they are claimed by key or removed at the end.
      let probe = cursor;
      while (probe && probe.nodeType === 1 && probe.hasAttribute('data-key')) probe = probe.nextSibling;
      if (probe && probe.nodeType === fresh.nodeType && probe.nodeName === fresh.nodeName) {
        match = probe;
      }
    }

    if (match) {
      if (match === cursor) {
        cursor = cursor.nextSibling;
      } else if (match.contains(document.activeElement)) {
        // The same reason, for a reorder: what is in the way steps behind
        // the node being typed in, and that node is not touched.
        const behind = match.nextSibling;
        while (cursor && cursor !== match) {
          const moved = cursor;
          cursor = cursor.nextSibling;
          live.insertBefore(moved, behind);
        }
        cursor = match.nextSibling;
      } else {
        live.insertBefore(match, cursor);
      }
      morphNode(match, fresh);
    } else {
      live.insertBefore(fresh, cursor);
    }
  }

  while (cursor) {
    const gone = cursor;
    cursor = cursor.nextSibling;
    live.removeChild(gone);
  }
}

function morphNode(live, fresh) {
  if (live.nodeType !== 1) {
    if (live.nodeValue !== fresh.nodeValue) live.nodeValue = fresh.nodeValue;
    return;
  }

  for (const { name, value } of Array.from(fresh.attributes)) {
    if (live.getAttribute(name) !== value) live.setAttribute(name, value);
  }
  for (const { name } of Array.from(live.attributes)) {
    if (!fresh.hasAttribute(name)) live.removeAttribute(name);
  }

  const tag = live.nodeName;
  if (tag === 'INPUT' || tag === 'TEXTAREA') {
    // The attribute is the model's value; the property is what is on screen.
    // While somebody is typing, what is on screen wins.
    // And a field that is given no value has none of the model's to go back
    // to: what is in it is half a thought somebody has looked away from.
    if (document.activeElement !== live && (tag !== 'INPUT' || fresh.hasAttribute('value'))) {
      const value = tag === 'INPUT' ? (fresh.getAttribute('value') || '') : fresh.textContent;
      if (live.value !== value) live.value = value;
    }
    if (tag === 'INPUT' && live.type === 'checkbox') live.checked = fresh.hasAttribute('checked');
    return;
  }
  // A subtree the page manages by hand between renders.
  if (live.hasAttribute('data-manual')) return;
  morphChildren(live, fresh);
}

// ---- Dates ----------------------------------------------------------------

// The clock is the system's setting, not the region's: "24-Hour Time" can be
// on in a locale that would otherwise write 2 PM, and the app tells the page
// which it is. Until it has, the region's own habit stands.
let timeFormat, hourFormat;
function buildFormats(hour12) {
  const cycle = hour12 === undefined ? {} : { hourCycle: hour12 ? 'h12' : 'h23' };
  timeFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit', ...cycle });
  hourFormat = hour12 === false
    ? new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
    : new Intl.DateTimeFormat(undefined, { hour: 'numeric', ...cycle });
}
buildFormats();
const weekdayFormat = new Intl.DateTimeFormat(undefined, { weekday: 'short' });
const dayFormat = new Intl.DateTimeFormat(undefined, { weekday: 'short', month: 'short', day: 'numeric' });

C.DAY = 86400000;
C.MIN = 60000;

C.startOfDay = function (ms) {
  const d = new Date(ms);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
};

// Built from calendar fields rather than added milliseconds, so a day that is
// 23 or 25 hours long still has its 3 pm where 3 pm is.
C.atMinutes = function (dayMs, minutes) {
  const d = new Date(dayMs);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 0, minutes).getTime();
};

C.minutesInto = function (ms) {
  const d = new Date(ms);
  return d.getHours() * 60 + d.getMinutes() + d.getSeconds() / 60;
};

C.addDays = function (dayMs, count) {
  const d = new Date(dayMs);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() + count).getTime();
};

C.time = (ms) => timeFormat.format(new Date(ms));
C.hourLabel = (hour) => hourFormat.format(new Date(2020, 0, 1, hour));
C.weekday = (ms) => weekdayFormat.format(new Date(ms));
C.dayLabel = (ms) => dayFormat.format(new Date(ms));

// "2:15 – 3:00 PM", saying the half of the day once when both ends share it.
C.timeRange = function (start, end) {
  const a = timeFormat.formatToParts(new Date(start));
  const b = timeFormat.formatToParts(new Date(end));
  const period = (parts) => (parts.find((p) => p.type === 'dayPeriod') || {}).value;
  if (period(a) && period(a) === period(b)) {
    const bare = a.filter((p) => p.type !== 'dayPeriod').map((p) => p.value).join('').trim();
    return `${bare} – ${C.time(end)}`;
  }
  return `${C.time(start)} – ${C.time(end)}`;
};

C.duration = function (minutes) {
  minutes = Math.round(minutes);
  if (minutes < 60) return `${minutes}m`;
  const rest = minutes % 60;
  return rest ? `${Math.floor(minutes / 60)}h ${rest}m` : `${minutes / 60}h`;
};

C.dateInputValue = function (ms) {
  const d = new Date(ms);
  const pad = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
};

C.timeInputValue = function (ms) {
  const d = new Date(ms);
  const pad = (n) => String(n).padStart(2, '0');
  return `${pad(d.getHours())}:${pad(d.getMinutes())}`;
};

// ---- Notes, read back ------------------------------------------------------

// Inline markdown only — bold, italic, code, strikethrough, links — with the
// line breaks left as typed. Headings and lists stay the characters they are:
// notes are jottings, and a line that starts with a dash is usually a dash.
C.inlineMarkdown = function (source) {
  const kept = [];
  const keep = (html) => { kept.push(html); return `\u0001${kept.length - 1}\u0001`; };
  const link = (url, text) => keep(`<a href="${url}" target="_blank" rel="noreferrer">${text}</a>`);
  let html = C.esc(source);
  // Code and links first, and out of the way: what is inside them is not
  // markdown, and an address with underscores in it is not emphasis.
  html = html.replace(/`([^`\n]+)`/g, (_, code) => keep(`<code>${code}</code>`));
  html = html.replace(/\[([^\]\n]+)\]\(((?:https?:\/\/|mailto:)[^)\s]+)\)/g, (_, text, url) => link(url, text));
  html = html.replace(/(^|[\s(])(https?:\/\/[^\s<]*[^\s<.,;:!?)])/g, (_, lead, url) => lead + link(url, url));
  html = html
    .replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[^\w])__([^_\n]+)__(?!\w)/g, '$1<strong>$2</strong>')
    .replace(/(^|[^*])\*([^*\s][^*\n]*)\*/g, '$1<em>$2</em>')
    .replace(/(^|[^\w])_([^_\s][^_\n]*)_(?!\w)/g, '$1<em>$2</em>')
    .replace(/~~([^~\n]+)~~/g, '<s>$1</s>');
  return html.replace(/\u0001(\d+)\u0001/g, (_, index) => kept[Number(index)]);
};

// ---- Small things ---------------------------------------------------------

C.clamp = (value, low, high) => Math.min(high, Math.max(low, value));

C.findTask = function (id) {
  if (!C.state) return null;
  for (const section of C.state.sections) {
    for (const item of section.items) {
      if (item.id === id) return item;
      for (const child of item.children) if (child.id === id) return child;
    }
  }
  if (C.state.detail && C.state.detail.id === id) return C.state.detail;
  return null;
};

let toastTimer = null;
C.toast = function (message) {
  if (!message) return;
  let node = document.getElementById('toast');
  if (!node) {
    node = document.createElement('div');
    node.id = 'toast';
    document.body.appendChild(node);
  }
  node.textContent = message;
  node.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => node.classList.remove('show'), 4200);
};

// Icons are drawn here rather than shipped as files: sixteen-point strokes
// that take the colour of the text around them.
const paths = {
  sidebar: '<rect x="2" y="3" width="12" height="10" rx="2.2"/><path d="M6 3v10"/>',
  list: '<path d="M5.5 4.5h8M5.5 8h8M5.5 11.5h8"/><path d="M2.6 4.5h.01M2.6 8h.01M2.6 11.5h.01" stroke-width="1.9"/>',
  search: '<circle cx="7" cy="7" r="4.4"/><path d="M10.3 10.3 13.6 13.6"/>',
  split: '<rect x="2" y="3" width="12" height="10" rx="2.2"/><path d="M8 3v10"/>',
  calendar: '<rect x="2" y="3" width="12" height="10.5" rx="2.2"/><path d="M2 6.5h12M5.3 1.8v2.4M10.7 1.8v2.4"/>',
  chevronLeft: '<path d="M9.8 3.5 5.5 8l4.3 4.5"/>',
  chevronRight: '<path d="M6.2 3.5 10.5 8l-4.3 4.5"/>',
  chevronDown: '<path d="M4 6.2 8 10l4-3.8"/>',
  plus: '<path d="M8 3.2v9.6M3.2 8h9.6"/>',
  check: '<path d="M3.6 8.4 6.6 11.3 12.4 4.9"/>',
  close: '<path d="M4.2 4.2l7.6 7.6M11.8 4.2l-7.6 7.6"/>',
  star: '<path d="M8 1.9l1.85 3.86 4.2.57-3.07 2.94.75 4.17L8 11.4l-3.73 2.04.75-4.17L1.95 6.33l4.2-.57z" fill="currentColor" stroke-linejoin="round"/>',
  upcoming: '<rect x="2" y="3" width="12" height="10.5" rx="2.2"/><path d="M2 6.5h12"/><path d="M5.2 9.6h.01M8 9.6h.01M10.8 9.6h.01" stroke-width="1.8"/>',
  tray: '<path d="M2.2 9.2 4 3.6h8l1.8 5.6v2.6a1 1 0 0 1-1 1H3.2a1 1 0 0 1-1-1z"/><path d="M2.4 9.2h3.2a2.4 2.4 0 0 0 4.8 0h3.2"/>',
  hourglass: '<path d="M4.2 2.2h7.6M4.2 13.8h7.6M5 2.2c0 3 3 3.6 3 5.8s-3 2.8-3 5.8M11 2.2c0 3-3 3.6-3 5.8s3 2.8 3 5.8"/>',
  review: '<rect x="2" y="3" width="12" height="10.5" rx="2.2"/><path d="M2 6.5h12"/><path d="M5.7 10 7.3 11.5l3.1-3"/>',
  done: '<circle cx="8" cy="8" r="6"/><path d="M5.4 8.2 7.2 10l3.4-3.8"/>',
  play: '<path d="M5.4 3.6v8.8L12.4 8z" fill="currentColor" stroke-linejoin="round"/>',
  stop: '<rect x="4.4" y="4.4" width="7.2" height="7.2" rx="1.4" fill="currentColor"/>',
  info: '<circle cx="8" cy="8" r="6"/><path d="M8 7.3v3.6"/><path d="M8 5.1h.01" stroke-width="1.9"/>',
  clock: '<circle cx="8" cy="8" r="6"/><path d="M8 4.6V8l2.3 1.5"/>',
  sort: '<path d="M2.5 4.5h11M4.5 8h7M6.5 11.5h3"/>',
  more: '<path d="M3.5 8h.01M8 8h.01M12.5 8h.01" stroke-width="2.2"/>',
  flag: '<path d="M4 14V2.6M4 3h7.6l-1.7 2.8L11.6 8.6H4"/>',
  folder: '<path d="M2 4.6a1 1 0 0 1 1-1h3l1.4 1.6H13a1 1 0 0 1 1 1v5.6a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1z"/>',
  tag: '<path d="M2.4 7.6V3.4a1 1 0 0 1 1-1h4.2l6 6-5.2 5.2z"/><path d="M5.4 5.4h.01" stroke-width="1.9"/>',
  timer: '<circle cx="8" cy="9" r="5"/><path d="M8 6.4V9M6.4 2h3.2"/>',
  trash: '<path d="M3 4.4h10M6.2 4.4V2.9h3.6v1.5M4.2 4.4l.6 8.2a1 1 0 0 0 1 .9h4.4a1 1 0 0 0 1-.9l.6-8.2"/>',
  note: '<path d="M3 4h10M3 8h10M3 12h6"/>',
  subtask: '<path d="M3 3v6.5a2 2 0 0 0 2 2h3"/><rect x="8.6" y="9" width="5" height="5" rx="1.4"/>',
  warning: '<path d="M8 2.4 14.2 13H1.8z" fill="currentColor" stroke-linejoin="round"/><path d="M8 6.6v3M8 11.3h.01" stroke="var(--on-warning, #fff)" stroke-width="1.3"/>',
  alert: '<path d="M8 2.6 14 13H2z" stroke-linejoin="round"/><path d="M8 6.8v2.9"/><path d="M8 11.4h.01" stroke-width="1.7"/>',
  sunrise: '<path d="M2 12.2h12M4.6 12.2a3.4 3.4 0 0 1 6.8 0M8 4.6V3M3.6 7.2 2.6 6.2M12.4 7.2l1-1"/>',
  minus: '<path d="M3.2 8h9.6"/>',
  todo: '<circle cx="8" cy="8" r="5.6"/>',
  doing: '<circle cx="8" cy="8" r="5.6"/><path d="M8 2.4a5.6 5.6 0 0 1 0 11.2z" fill="currentColor" stroke="none"/>',
  cancelled: '<circle cx="8" cy="8" r="5.6"/><path d="M5.8 5.8l4.4 4.4M10.2 5.8l-4.4 4.4"/>',
  bell: '<path d="M3.2 11.4h9.6c-.9-.9-1.2-1.9-1.2-4.2a3.6 3.6 0 0 0-7.2 0c0 2.3-.3 3.3-1.2 4.2z"/><path d="M6.8 13.4a1.3 1.3 0 0 0 2.4 0"/>',
  repeat: '<path d="M3 7.6V6.8a2.6 2.6 0 0 1 2.6-2.6H13M10.8 2l2.2 2.2-2.2 2.2M13 8.4v.8a2.6 2.6 0 0 1-2.6 2.6H3M5.2 14 3 11.8l2.2-2.2"/>',
  pin: '<path d="M8 14s4.6-4.1 4.6-7.4a4.6 4.6 0 0 0-9.2 0C3.4 9.9 8 14 8 14z"/><circle cx="8" cy="6.6" r="1.6"/>',
  link: '<path d="M6.8 9.2a2.5 2.5 0 0 0 3.5 0l2-2a2.5 2.5 0 0 0-3.5-3.5l-.8.8M9.2 6.8a2.5 2.5 0 0 0-3.5 0l-2 2a2.5 2.5 0 0 0 3.5 3.5l.8-.8"/>',
  people: '<circle cx="6" cy="5.6" r="2.3"/><path d="M1.8 13c.3-2.4 1.9-3.8 4.2-3.8s3.9 1.4 4.2 3.8M10.6 3.5a2.3 2.3 0 0 1 0 4.2M12 9.6c1.3.5 2 1.7 2.2 3.4"/>',
  pause: '<circle cx="8" cy="8" r="6"/><path d="M6.6 6v4M9.4 6v4"/>',
};

C.icon = function (name, size = 16) {
  return `<svg class="icon" width="${size}" height="${size}" viewBox="0 0 16 16" fill="none" `
    + `stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" `
    + `aria-hidden="true">${paths[name] || ''}</svg>`;
};
