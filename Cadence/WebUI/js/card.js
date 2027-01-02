// The card an open task is shown in, and the one for a calendar event.
//
// It lies over the window beside what was pressed, with an arrow back to it,
// the way the system's Calendar does it. It was a panel docked at the right
// edge, and that took its width from the calendar: every title in the month
// was cut shorter in order to read one of them. On a phone it is the whole
// screen, and nothing here places it.

(function () {
  const esc = C.esc;
  const GAP = 11;
  const EDGE = 10;
  const SLOP = 9;
  const root = document.getElementById('app');
  const quote = (value) => CSS.escape(String(value));

  // What the card was opened from: {key, selector}. The same task can be a row
  // in the list and a line in the calendar, and it belongs to the one pressed.
  let from = null;
  // Where it is: {key, side, x, y, at}.
  let placed = null;
  // Something in it is being used. What is changed there can move the thing it
  // points at, and the card going along would take the button from under the
  // pointer.
  let held = false;
  // What the page has told the window it covers.
  let covers = null;

  C.cardFrom = (key, selector) => { from = { key, selector }; };
  C.cardRect = () => covers;
  const cardKey = () => {
    if (C.ui.event) return `e:${C.ui.event.id}:${C.ui.event.day}`;
    return C.state.detail ? C.state.detail.id : null;
  };
  C.cardOpen = () => !!C.state && !!cardKey();

  // ---- An event ------------------------------------------------------------

  // The open one, as the calendar has it now. It is on a day as well as having
  // an id: one that lasts a week is drawn seven times.
  function shownEvent() {
    const open = C.ui.event;
    if (!open) return null;
    const { calendar } = C.state;
    const day = calendar.days.indexOf(open.day);
    const found = day < 0 ? null
      : (calendar.allDay[day].events.find((item) => item.id === open.id)
        || calendar.busy.find((item) => item.day === day && item.id === open.id && item.start === open.start));
    return found ? Object.assign({ allDay: !('day' in found) }, found) : null;
  }

  C.eventIsOpen = (id, index, start) => !!C.ui.event && C.ui.event.id === id
    && C.ui.event.day === C.state.calendar.days[index] && (start == null || C.ui.event.start === start);

  C.openEvent = function (id, index, start) {
    const day = C.state.calendar.days[index];
    if (C.eventIsOpen(id, index, start)) return;
    C.flushNotes();
    const open = { id, day, start, more: null };
    C.ui.event = open;
    C.select([], null);
    if (C.state.detail) C.call('inspect', {}).catch(() => {});
    C.render();
    const event = shownEvent();
    if (!event) return;
    // Where, who and what it says are asked for when they are wanted, and not
    // sent with every change to everybody looking.
    C.call('eventDetails', { id, start: event.start }).then((more) => {
      if (C.ui.event !== open) return;
      open.more = more;
      C.render();
    }).catch(() => {});
  };

  // Invitations are often written as a web page. Parsed apart from this one,
  // where nothing in it can run or load, and only its words are kept.
  function plain(text) {
    if (!/<\/?(br|p|div|span|a|b|ul|ol|li|html)\b[^>]*>/i.test(text)) return text;
    const broken = text.replace(/<br\s*\/?>|<\/(p|div|li)>/gi, '\n');
    return new DOMParser().parseFromString(broken, 'text/html').body.textContent.replace(/\n{3,}/g, '\n\n').trim();
  }

  function when(event) {
    const year = new Date(C.state.today).getFullYear();
    const day = (ms) => new Date(ms).toLocaleDateString(undefined, {
      weekday: 'short', month: 'short', day: 'numeric', ...(new Date(ms).getFullYear() === year ? {} : { year: 'numeric' }),
    });
    const ends = event.ends || event.end;
    // Midnight at the end of a day is that day's.
    const last = C.startOfDay(Math.max(event.start, ends - 1));
    const oneDay = last === C.startOfDay(event.start);
    if (event.allDay) return oneDay ? `${day(event.start)}, all day` : `${day(event.start)} – ${day(last)}`;
    return oneDay ? `${day(event.start)}, ${C.timeRange(event.start, ends)}`
      : `${day(event.start)}, ${C.time(event.start)} – ${day(ends)}, ${C.time(ends)}`;
  }

  C.renderEvent = function () {
    const event = shownEvent();
    if (!event) { C.ui.event = null; return null; }
    const more = C.ui.event.more || {};
    const notes = plain(more.notes || '').trim();
    const line = (icon, html) => `<div class="fact">${C.icon(icon, 14)}<span>${html}</span></div>`;
    return `<aside class="detail event" data-key="detail" role="dialog" aria-label="${esc(event.title)}" style="--c:${esc(event.color)}">`
      + `<i class="arrow"></i>`
      + `<div class="detail-head"><button class="icon-btn" data-action="detail-close" title="Close (Esc)">${C.icon('close')}</button></div>`
      + `<div class="detail-scroll" data-key="body:${esc(event.id)}">`
      + `<div class="detail-title-row"><i class="dot"></i><div class="detail-title">${esc(event.title)}</div></div>`
      + `<div class="facts">`
      + line('clock', esc(when(event)))
      + (event.calendar ? line('calendar', esc(event.calendar)) : '')
      + (more.location ? line('pin', C.inlineMarkdown(more.location)) : '')
      + (more.url ? line('link', C.inlineMarkdown(more.url)) : '')
      + (more.people && more.people.length ? line('people', esc(more.people.join(', '))) : '')
      + `</div>`
      + (notes ? `<div class="block-title">NOTES</div><div class="detail-notes rendered">${C.inlineMarkdown(notes)}</div>` : '')
      + `</div></aside>`;
  };

  // ---- Where it goes -------------------------------------------------------

  // As much of a thing as can be seen, or null for none of it.
  function visible(node) {
    const pane = node.closest('.pane');
    if (!pane || (C.ui.layout === 'calendar' && pane.classList.contains('list')) || (C.ui.layout === 'list' && pane.classList.contains('cal'))) return null;
    const box = node.getBoundingClientRect();
    const clip = (node.closest('.list-scroll, .cal-scroll, .month-list, .cal-board') || pane).getBoundingClientRect();
    const rect = {
      left: Math.max(box.left, clip.left), right: Math.min(box.right, clip.right),
      top: Math.max(box.top, clip.top), bottom: Math.min(box.bottom, clip.bottom),
    };
    return rect.right - rect.left > 3 && rect.bottom - rect.top > 2 ? { node, rect } : null;
  }

  function anchor(key) {
    const selectors = from && from.key === key ? [from.selector] : [];
    if (!C.ui.event) {
      const id = quote(key);
      const inList = `.row[data-id="${id}"]`;
      const inCalendar = [`.entry.block[data-task="${id}"]`, `[data-allday-task="${id}"]`];
      selectors.push(...(C.ui.focusArea === 'calendar' ? [...inCalendar, inList] : [inList, ...inCalendar]));
    }
    for (const selector of selectors) {
      for (const node of document.querySelectorAll(selector)) {
        const found = visible(node);
        if (found) return found;
      }
    }
    return null;
  }

  // A row the width of the window has no room beside it, but past the end of
  // its words it does.
  function words({ node, rect }) {
    const title = node.querySelector('.row-title, .entry-title, .name');
    if (!title) return null;
    const range = document.createRange();
    range.selectNodeContents(title);
    return { ...rect, right: Math.min(rect.right, range.getBoundingClientRect().right + 4) };
  }

  const near = (a, b) => !!a && !!b && ['left', 'right', 'top', 'bottom'].every((edge) => Math.abs(a[edge] - b[edge]) < 3);

  C.placeCard = function () {
    const key = C.state ? cardKey() : null;
    if (!key || C.phone()) { placed = null; covers = null; delete root.dataset.side; return; }
    // Out of sight while something is carried, and put back when it is down.
    if (C.dragging) return;
    const card = document.querySelector('.detail');
    const w = card.offsetWidth;
    const h = card.offsetHeight;
    const inX = (x) => C.clamp(x, EDGE, Math.max(EDGE, innerWidth - w - EDGE));
    const inY = (y) => C.clamp(y, EDGE, Math.max(EDGE, innerHeight - h - EDGE));
    const found = anchor(key);
    const whole = found && found.rect;
    const same = placed && placed.key === key;

    let spot;
    if (same && (held || !whole)) {
      spot = { ...placed, x: inX(placed.x), y: inY(placed.y) };
      if (!near(whole, placed.whole)) spot.side = 'none';
      else if (spot.side === 'none') spot.side = placed.meant;
    } else if (!whole) {
      spot = { side: 'none', at: null, x: inX((innerWidth - w) / 2), y: inY((innerHeight - h) / 3) };
    } else {
      const sides = (at) => ({
        right: innerWidth - at.right - GAP - EDGE >= w,
        left: at.left - GAP - EDGE >= w,
        below: innerHeight - at.bottom - GAP - EDGE >= h,
        above: at.top - GAP - EDGE >= h,
      });
      const pick = (at, names) => {
        const fits = sides(at);
        const side = same && names.includes(placed.side) && fits[placed.side] ? placed.side : names.find((name) => fits[name]);
        return side && { side, at };
      };
      const text = words(found);
      const choice = pick(whole, ['right', 'left']) || (text && pick(text, ['right'])) || pick(whole, ['below', 'above'])
        || { side: 'none', at: whole };
      const { side, at } = choice;
      const beside = side === 'right' || side === 'left';
      spot = {
        side, at,
        x: inX(side === 'right' ? at.right + GAP : (side === 'left' ? at.left - GAP - w
          : (side === 'none' ? innerWidth : (at.left + at.right - w) / 2))),
        y: inY(beside || side === 'none' ? (at.top + at.bottom) / 2 - Math.min(h / 2, 150) : (side === 'below' ? at.bottom + GAP : at.top - GAP - h)),
      };
    }
    spot.key = key;
    spot.whole = same && held ? placed.whole : whole;
    spot.meant = same && held ? placed.meant : spot.side;
    if (!same) held = false;
    placed = spot;

    const set = (name, value) => root.style.setProperty(name, `${Math.round(value)}px`);
    set('--card-x', spot.x);
    set('--card-y', spot.y);
    if (spot.at) {
      set('--arrow-x', C.clamp((spot.at.left + spot.at.right) / 2 - spot.x, 20, w - 20));
      set('--arrow-y', C.clamp((spot.at.top + spot.at.bottom) / 2 - spot.y, 20, h - 20));
    }
    root.dataset.side = spot.side;
    covers = [Math.round(spot.x), Math.round(spot.y), w, h];
  };

  document.addEventListener('scroll', (event) => {
    if (!placed || (event.target.closest && event.target.closest('.detail, .menu'))) return;
    held = false;
    C.placeCard();
    C.reportChrome();
  }, true);
  window.addEventListener('resize', () => { held = false; });
  document.addEventListener('keydown', (event) => {
    if (event.target.closest && event.target.closest('.detail, .menu')) held = true;
  }, true);

  // ---- Opening it and putting it away --------------------------------------

  // What a press was on, said when it lands: by the time it is let go the page
  // may have been drawn again.
  function pressedOn(target) {
    if (!target.closest || target.closest('.detail, .menu, #toast')) return { inside: true };
    const event = target.closest('[data-event]');
    if (event) return { event };
    const thing = target.closest('.entry.block, [data-session], [data-allday-task], .row[data-id]');
    if (!thing) return {};
    const { block, session, alldayTask } = thing.dataset;
    const id = thing.dataset.task || alldayTask || thing.dataset.id;
    return {
      id,
      row: thing.matches('.row') && !target.closest('button'),
      selector: block ? `.entry.block[data-block="${quote(block)}"]`
        : (session ? `[data-session="${quote(session)}"]` : (alldayTask ? `[data-allday-task="${quote(id)}"]` : `.row[data-id="${quote(id)}"]`)),
    };
  }

  let tap = null;
  document.addEventListener('pointerdown', (event) => {
    tap = null;
    if (!C.state || C.swallowClick) return;
    const on = pressedOn(event.target);
    held = !!on.inside;
    if (on.id) C.cardFrom(on.id, on.selector);
    if (event.button === 0 && !on.inside) tap = { on, x: event.clientX, y: event.clientY };
  });
  document.addEventListener('pointercancel', () => { tap = null; });
  document.addEventListener('pointerup', (event) => {
    const pressed = tap;
    tap = null;
    if (!pressed || C.swallowClick || C.dragging) return;
    if (Math.hypot(event.clientX - pressed.x, event.clientY - pressed.y) > SLOP) return;
    const { on } = pressed;
    if (on.event) {
      const { event: id, start } = on.event.dataset;
      const holder = on.event.closest('[data-dayhead], [data-col]');
      const index = Number(holder.dataset.dayhead || holder.dataset.col);
      const at = start ? Number(start) : undefined;
      C.cardFrom(`e:${id}:${C.state.calendar.days[index]}`,
        `[data-${holder.dataset.dayhead ? 'dayhead' : 'col'}="${index}"] [data-event="${quote(id)}"]${start ? `[data-start="${start}"]` : ''}`);
      C.openEvent(id, index, at);
      return;
    }
    if (!C.cardOpen()) return;
    if (!on.id) { C.actions['detail-close'](); return; }
    if (C.ui.event) { C.ui.event = null; C.invalidate(); }
    // It follows the selection, which a press on the row already selected
    // does not change.
    else if (on.row && !event.metaKey && !event.shiftKey && C.state.detail.id !== on.id) C.call('inspect', { id: on.id }).catch(() => {});
  });
})();
