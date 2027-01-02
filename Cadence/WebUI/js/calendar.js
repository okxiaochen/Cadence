// The calendar: days first, and hours for when they are wanted.
//
// Most tasks have a day and no time, so a month or a week is days with what is
// on each of them, readable and in full. The hours are under that: always for
// one day, and for three or seven when `C.ui.hours` is on.

(function () {
  const esc = C.esc;

  C.hourHeight = () => C.ui.hourHeight || C.state.prefs.hourHeight;

  // How tall a block has to be before it gets its own line for the time, and
  // how short before it stops trying to show one at all.
  function density(height) {
    if (height < 15) return ' tiny';
    if (height < 30) return ' short';
    if (height >= 58) return ' roomy';
    return '';
  }

  function geometry(entry, hh) {
    const top = C.minutesInto(entry.start) / 60 * hh;
    const minutes = (entry.end - entry.start) / C.MIN;
    const height = Math.max(3, minutes / 60 * hh - 1);
    const left = entry.column / entry.columns * 100;
    const width = entry.span / entry.columns * 100;
    // How many lines of title fit: all of them when the time is left out, one
    // fewer when it is shown. Which of the two applies is the stylesheet's
    // call, because it depends on how wide the column turned out to be.
    const lines = Math.max(1, Math.floor((height - 5) / 15));
    return {
      top, height,
      style: `top:${top.toFixed(1)}px;height:${height.toFixed(1)}px;left:calc(${left.toFixed(3)}% + 2px);`
        + `width:calc(${width.toFixed(3)}% - 4px);--lines:${lines};--lines-timed:${Math.max(1, lines - 1)}`,
    };
  }

  function entryHTML(entry, hh) {
    const g = geometry(entry, hh);
    const dragging = C.dragging && C.dragging.kind === 'block' && C.dragging.id === entry.id ? C.dragging : null;
    const settling = C.settling && C.settling.id === entry.id;
    const label = C.timeRange(entry.start, entry.end);

    if (entry.kind === 'session') {
      // Time that was spent, beside the block that planned it. Ten minutes is
      // four points tall at the usual zoom, so it has a floor: a record too
      // small to read or to press is not much of a record.
      const height = Math.max(22, g.height);
      const length = C.duration(Math.max(1, Math.round((entry.seconds || 0) / 60)));
      const range = entry.running ? `${C.time(entry.start)} – now` : label;
      const tip = `${entry.title}${entry.running ? ' — timing now' : ''}\n${range} · ${length}${entry.note ? `\n${entry.note}` : ''}`;
      return `<div class="entry session${entry.running ? ' running' : ''}${density(height)}" data-key="s:${esc(entry.id)}" `
        + `data-task="${esc(entry.taskID)}" data-session="${esc(entry.id)}" title="${esc(tip)}" role="button" `
        + `aria-label="${esc(`Recorded: ${entry.title}, ${range}, ${length}`)}" `
        + `style="--c:${esc(entry.color)};${g.style};height:${height.toFixed(1)}px">`
        + `<div class="entry-title">${C.icon('timer', 10)}${esc(entry.title)}</div>`
        + `<div class="entry-time"><span class="range">${esc(range)} · </span>${length}</div></div>`;
    }

    const classes = ['entry', 'block'];
    if (C.ui.selectedBlock === entry.id) classes.push('selected');
    if (entry.done) classes.push('done');
    if (dragging) classes.push(dragging.mode === 'move' ? 'lifted' : 'hidden');
    if (settling) classes.push('hidden');
    // Two things in one stretch of time. Not while it is in the air: where
    // it is being carried over is not where it is.
    const conflict = entry.conflicts && !dragging;
    if (conflict) classes.push('conflict');
    // Said on hover as well, because a narrow column shows no time at all.
    const tip = `${entry.title}\n${label}${conflict ? '\nOverlaps another block or a calendar event' : ''}`;
    return `<div class="${classes.join(' ')}${density(g.height)}" data-key="b:${esc(entry.id)}" `
      + `data-block="${esc(entry.id)}" data-task="${esc(entry.taskID)}" role="button" `
      + `aria-label="${esc(`${entry.title}, ${label}${conflict ? ', overlaps something else' : ''}`)}" `
      + `${C.dragging ? '' : `title="${esc(tip)}" `}`
      + `style="--c:${esc(entry.color)};${g.style}${C.settled === entry.id ? ';transition:none' : ''}">`
      + (conflict ? `<span class="clash">${C.icon('warning', 10)}</span>` : '')
      + `<div class="entry-title">${esc(entry.title)}</div><div class="entry-time">${esc(label)}</div>`
      + `<div class="grip top" data-grip="start"></div><div class="grip bottom" data-grip="end"></div>`
      + `</div>`;
  }

  function busyHTML(event, hh) {
    const top = C.minutesInto(event.start) / 60 * hh;
    const height = Math.max(3, (event.end - event.start) / C.MIN / 60 * hh - 1);
    return `<div class="entry busy${density(height)}${C.eventIsOpen(event.id, event.day, event.start) ? ' selected' : ''}" data-key="e:${esc(event.id)}:${event.start}" `
      + `data-event="${esc(event.id)}" data-start="${event.start}" role="button" title="${esc(event.title)}" `
      + `style="--c:${esc(event.color)};top:${top.toFixed(1)}px;height:${height.toFixed(1)}px;left:2px;right:2px">`
      + `<div class="entry-title">${esc(event.title)}</div></div>`;
  }

  // Whether the hours are on show, and so whether a drop can mean a time.
  C.hasGrid = () => C.state.calendar.scale === 'day' || (C.state.calendar.scale !== 'month' && C.ui.hours);

  // A pane with no room for seven titles side by side: a month is then marks
  // with all of its days' lists under it, and a week is a day after another.
  const NARROW = 520;
  const pane = () => document.querySelector('.pane.cal .pane-inner');
  const narrow = () => {
    if (C.phone()) return true;
    const node = pane();
    // Not while the pane is being opened: it starts at nothing.
    if (node && node.clientWidth > 60) C.ui.calWidth = node.clientWidth;
    return (C.ui.calWidth || 900) < NARROW;
  };

  // "10 AM" for ten o'clock, in a column where every letter is one less of
  // the title.
  const shortTime = (ms) => C.time(ms).replace(/:00(?=\s?[AP]M)/i, '');

  // Everything on a day that is not drawn on the grid: what lasts all of it,
  // what is to be done on it, what has an hour, and what is done.
  function itemsOn(index, withTimes) {
    const { calendar } = C.state;
    const lane = calendar.allDay[index] || { events: [], tasks: [] };
    const task = (item) => Object.assign({ kind: 'task', key: 't:' + item.id }, item);
    const timed = !withTimes ? [] : calendar.entries
      .filter((entry) => entry.day === index && entry.kind === 'block')
      .map((entry) => ({ kind: 'task', key: 'b:' + entry.id, id: entry.taskID, title: entry.title, color: entry.color, done: entry.done, at: entry.start, end: entry.end }))
      .concat(calendar.busy.filter((event) => event.day === index)
        .map((event) => ({ kind: 'event', id: event.id, day: index, key: 'e:' + event.id + event.start, title: event.title, color: event.color, at: event.start, end: event.end })))
      .sort((a, b) => a.at - b.at);
    return lane.events.map((event) => ({ kind: 'event', id: event.id, day: index, key: 'e:' + event.id, title: event.title, color: event.color }))
      .concat(lane.tasks.filter((item) => !item.done).map(task), timed, lane.tasks.filter((item) => item.done).map(task));
  }

  function itemHTML(item) {
    const time = item.at ? `<span class="at">${esc(shortTime(item.at))}</span>` : '';
    const tip = item.title + (item.at ? `\n${C.timeRange(item.at, item.end)}` : '');
    if (item.kind === 'event') {
      return `<div class="day-item event${C.eventIsOpen(item.id, item.day, item.at) ? ' selected' : ''}" data-key="${esc(item.key)}" `
        + `data-event="${esc(item.id)}"${item.at ? ` data-start="${item.at}"` : ''} role="button" style="--c:${esc(item.color)}" title="${esc(tip)}">`
        + `<i class="dot"></i><span class="name">${time}${esc(item.title)}</span></div>`;
    }
    const lifted = C.dragging && C.dragging.kind === 'task' && C.dragging.ids.includes(item.id);
    return `<div class="day-item task${item.done ? ' done' : ''}${C.ui.selection.includes(item.id) ? ' selected' : ''}${lifted ? ' lifted' : ''}" `
      + `data-key="${esc(item.key)}" data-id="${esc(item.id)}" data-allday-task="${esc(item.id)}" style="--c:${esc(item.color)}" ${C.dragging ? '' : `title="${esc(tip)}"`}>`
      + `<button class="check${item.done ? ' on' : ''}" data-action="toggle-done" role="checkbox" aria-checked="${!!item.done}" `
      + `aria-label="${esc((item.done ? 'Reopen ' : 'Complete ') + item.title)}">${C.icon('check', 9)}</button>`
      + `<span class="name">${time}${esc(item.title)}</span></div>`;
  }

  // Where a new task is being typed, if it is on this day.
  const fieldHTML = (day) => `<input type="text" class="day-field" data-key="field" data-role="cal-add" data-day="${day}" placeholder="New task" spellcheck="false">`;
  const addHTML = (day) => (C.ui.calAdd === day ? fieldHTML(day) : '')
    + `<div class="rest" data-key="rest" data-action="cal-add" data-day="${day}"></div>`;

  const target = (index) => C.dragTarget && C.dragTarget.kind === 'allday' && C.dragTarget.day === index;

  function dayClasses(day, index) {
    const date = new Date(day);
    const weekday = date.getDay();
    const { month } = C.state.calendar;
    const out = month != null && date.getMonth() !== new Date(month).getMonth();
    return (day === C.state.today ? ' today' : '') + (weekday === 0 || weekday === 6 ? ' weekend' : '')
      + (out ? ' out' : '') + (target(index) ? ' drop' : '');
  }

  // A day of a week, or the only one: its name, and all of what is on it.
  // `field` is for a day that always has somewhere to type.
  function dayColumn(day, index, field) {
    return `<div class="dayhead${dayClasses(day, index)}${field ? ' picked' : ''}" data-key="d:${index}" data-dayhead="${index}">`
      + `<button class="dayhead-date" data-action="cal-open-day" data-day="${day}" title="Show this day">`
      + `<span class="dow">${esc(C.weekday(day))}</span><span class="num">${new Date(day).getDate()}</span></button>`
      + `<div class="day-items">${itemsOn(index, !C.hasGrid()).map(itemHTML).join('')}${field || addHTML(day)}</div></div>`;
  }

  // How tall a line in a month is, and what is above the first of them.
  const LINE = 20;
  const HEAD = 27;

  function monthHTML(calendar, small) {
    const { days } = calendar;
    const weeks = days.length / 7;
    const names = days.slice(0, 7).map((day) => `<span>${esc(C.weekday(day))}</span>`).join('');
    const first = (day) => new Date(day).getDate() === 1;

    if (small) {
      const picked = pickedIndex(calendar);
      const cells = days.map((day, index) => {
        const items = itemsOn(index, true);
        const date = new Date(day);
        return `<button class="month-cell${dayClasses(day, index)}${index === picked ? ' picked' : ''}" data-key="m:${index}" data-dayhead="${index}" `
          + `data-action="cal-pick" data-day="${day}" aria-pressed="${index === picked}" `
          + `aria-label="${esc(`${date.toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' })}, ${items.length}`)}">`
          + `<span class="num">${date.getDate()}</span>`
          + `<span class="marks">${items.slice(0, 4).map((item) => `<i class="${item.done ? 'done' : ''}${item.kind === 'event' ? ' event' : ''}" style="--c:${esc(item.color)}"></i>`).join('')}</span></button>`;
      }).join('');
      // Every day of the month with something on it, and the picked one
      // whatever is: a month read a day at a time is thirty presses.
      const lists = days.map((day, index) => {
        if (!inMonth(day)) return '';
        if (index === picked) {
          return dayColumn(day, index, `<div class="day-new" data-key="new"><span class="plus">${C.icon('plus', 13)}</span>${fieldHTML(day)}</div>`);
        }
        return itemsOn(index, true).length ? dayColumn(day, index) : '';
      }).join('');
      return `<div class="month small" data-key="month"><div class="month-names">${names}</div>`
        + `<div class="month-weeks" data-key="weeks" style="--weeks:${weeks}">${cells}</div>`
        + `<div class="month-list stacked" data-key="list:${calendar.month}"><div class="dayheads">${lists}</div></div></div>`;
    }

    const fits = Math.max(1, C.ui.monthFits || 4);
    const cells = days.map((day, index) => {
      const items = itemsOn(index, true);
      const room = fits - (C.ui.calAdd === day ? 1 : 0);
      const shown = items.length > room ? items.slice(0, Math.max(0, room - 1)) : items;
      const more = items.length - shown.length;
      const date = new Date(day);
      const name = first(day) ? date.toLocaleDateString(undefined, { month: 'short', day: 'numeric' }) : date.getDate();
      return `<div class="month-cell${dayClasses(day, index)}" data-key="m:${index}" data-dayhead="${index}">`
        + `<div class="cell-head"><button class="num" data-action="cal-open-day" data-day="${day}" title="Show this day">${esc(name)}</button>`
        + `<span class="rest" data-action="cal-add" data-day="${day}"></span>`
        + `<button class="cell-add" data-action="cal-add" data-day="${day}" title="New task on this day">${C.icon('plus', 12)}</button></div>`
        + shown.map(itemHTML).join('')
        + (more ? `<button class="day-more" data-key="more" data-action="allday-more" data-day="${index}" data-shown="${shown.length}" title="Show the rest of this day">${more} more</button>` : '')
        + addHTML(day) + `</div>`;
    }).join('');
    return `<div class="month" data-key="month"><div class="month-names">${names}</div>`
      + `<div class="month-weeks" data-key="weeks" style="--weeks:${weeks}">${cells}</div></div>`;
  }

  const sameMonth = (a, b) => {
    const [one, other] = [new Date(a), new Date(b)];
    return one.getMonth() === other.getMonth() && one.getFullYear() === other.getFullYear();
  };
  const inMonth = (day) => sameMonth(day, C.state.calendar.month);

  // The day a small month's list is at, and the one with a field to type in:
  // the one pressed, or today, or the first of a month that has neither.
  function pickedIndex(calendar) {
    const day = [C.ui.calPicked, C.state.today].find((one) => one != null && inMonth(one));
    return Math.max(0, calendar.days.indexOf(day == null ? calendar.month : day));
  }

  // That day at the top of the list, or as near as the list goes.
  function showPicked(behavior) {
    const list = document.querySelector('.month-list');
    const day = list && list.querySelector(`[data-dayhead="${pickedIndex(C.state.calendar)}"]`);
    if (day) list.scrollTo({ top: list.scrollTop + day.getBoundingClientRect().top - list.getBoundingClientRect().top, behavior });
  }

  // The range in as few characters as say it: no year while it is this one,
  // the month once when both ends share it.
  function compactTitle(calendar) {
    const days = calendar.days;
    const first = new Date(days[0]);
    const last = new Date(days[days.length - 1]);
    if (calendar.month != null) {
      const shown = new Date(calendar.month);
      const thisYear = shown.getFullYear() === new Date(C.state.today).getFullYear();
      return shown.toLocaleDateString(undefined, thisYear ? { month: 'long' } : { month: 'short', year: 'numeric' });
    }
    const month = (date) => date.toLocaleDateString(undefined, { month: 'short' });
    const year = C.phone() || last.getFullYear() === new Date(C.state.today).getFullYear() ? '' : `, ${last.getFullYear()}`;
    if (days.length === 1) {
      return first.toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' }) + year;
    }
    if (first.getMonth() === last.getMonth()) return `${month(first)} ${first.getDate()} – ${last.getDate()}${year}`;
    return `${month(first)} ${first.getDate()} – ${month(last)} ${last.getDate()}${year}`;
  }

  C.renderCalendar = function (isFirst, isLast) {
    const { calendar } = C.state;
    const ui = C.ui;
    const hh = C.hourHeight();
    const count = calendar.days.length;
    const now = Date.now();
    const isMonth = calendar.scale === 'month';
    const hasGrid = C.hasGrid();
    const small = narrow();

    let columns = '';
    for (let index = 0; hasGrid && index < count; index += 1) {
      const entries = calendar.entries.filter((entry) => entry.day === index).map((entry) => entryHTML(entry, hh)).join('');
      const busy = calendar.busy.filter((event) => event.day === index).map((event) => busyHTML(event, hh)).join('');
      columns += `<div class="cal-col${calendar.days[index] === C.state.today ? ' today' : ''}" data-key="c:${index}" data-col="${index}" `
        + `style="left:${(index / count * 100).toFixed(4)}%;width:${(100 / count).toFixed(4)}%">${busy}${entries}</div>`;
    }

    const todayIndex = calendar.days.indexOf(C.state.today);
    const nowLine = todayIndex >= 0
      ? `<div class="now-line" data-key="now" style="top:${(C.minutesInto(now) / 60 * hh).toFixed(1)}px;`
        + `left:${(todayIndex / count * 100).toFixed(4)}%;width:${(100 / count).toFixed(4)}%"></div>`
      : '';

    let hours = '';
    for (let hour = 1; hour < 24; hour += 1) {
      hours += `<div class="hour-label" style="top:${hour * hh}px">${esc(C.hourLabel(hour))}</div>`;
    }

    const banner = calendar.access === 'unknown'
      ? `<div class="cal-banner" data-key="banner"><span>Show your existing calendar events as busy time?</span>`
        + `<button class="link" data-action="connect-calendar">Connect Calendar</button></div>`
      : (calendar.access === 'denied'
        ? `<div class="cal-banner" data-key="banner">Calendar access is off — allow it in System Settings › Privacy to see busy time.</div>`
        : '');

    return `<section class="pane cal${isFirst ? ' first' : ''}" data-key="cal">`
      + `<div class="pane-inner">`
      + `<header class="pane-head${isMonth || calendar.scale === 'day' ? '' : ' with-hours'}" data-chrome>`
      + (isFirst && !C.sidebarDocked() ? `<button class="icon-btn" data-action="toggle-sidebar" title="Show sidebar (⌃⌘S)">${C.icon('sidebar')}</button>` : '')
      // The title is the way to any other month or day. In a narrow pane it is
      // also the way to the scales and to today, which have lost their own
      // buttons to make room for it.
      + `<button class="cal-title" data-action="cal-title-menu" title="${esc(calendar.title)}"><span class="long">${esc(calendar.title)}</span>`
      + `<span class="short">${esc(compactTitle(calendar))}</span>${C.icon('chevronDown', 12)}</button>`
      + `<span class="spacer"></span>`
      + `<div class="cal-nav">`
      + `<button class="icon-btn" data-action="cal-prev" title="Previous (⌥←)">${C.icon('chevronLeft')}</button>`
      + `<button class="text-btn" data-action="cal-today" title="Jump to today (⇧⌘T)">Today</button>`
      + `<button class="icon-btn" data-action="cal-next" title="Next (⌥→)">${C.icon('chevronRight')}</button>`
      + `</div>`
      + (isMonth || calendar.scale === 'day' ? '' : `<button class="text-btn hours${C.ui.hours ? ' on' : ''}" data-action="cal-hours" aria-pressed="${C.ui.hours}" `
        + `title="${C.ui.hours ? 'Put the hours away' : 'Show the hours, to give things a time'}">${C.icon('clock', 13)}<span>Hours</span></button>`)
      + (!hasGrid ? '' : `<div class="zoom">`
      + `<button class="icon-btn" data-action="cal-zoom" data-by="-8" title="Zoom out"${hh <= 24 ? ' disabled' : ''}>${C.icon('minus', 14)}</button>`
      + `<button class="icon-btn" data-action="cal-zoom" data-by="8" title="Zoom in"${hh >= 200 ? ' disabled' : ''}>${C.icon('plus', 14)}</button>`
      + `</div>`)
      + `<div class="segmented scales">${calendar.scales.map((scale) => (
        `<button class="${scale.id === calendar.scale ? 'on' : ''}" data-action="cal-scale" data-scale="${esc(scale.id)}">${esc(scale.title)}</button>`)).join('')}</div>`
      + (isLast ? C.layoutSwitch() : '')
      + `</header>`
      + banner
      + (isMonth ? monthHTML(calendar, small)
        : `<div class="cal-board${hasGrid ? ' over-grid' : ''}${small && !hasGrid ? ' stacked' : ''}" data-key="board">`
          + (hasGrid ? '<div class="cal-gutter"></div>' : '')
          + `<div class="dayheads${count === 1 ? ' one' : ''}">${calendar.days.map((day, index) => dayColumn(day, index)).join('')}</div></div>`)
      + (!hasGrid ? '' : `<div class="cal-scroll" data-key="scroll">`
      + `<div class="cal-body" style="height:${24 * hh}px;--hh:${hh}px">`
      + `<div class="cal-gutter">${hours}</div>`
      + `<div class="cal-cols">${columns}${nowLine}<div class="cal-overlay" data-key="overlay" data-manual></div></div>`
      + `</div></div>`)
      + `</div>`
      + `</section>`;
  };

  // ---- Geometry, shared with the drag code -------------------------------

  // Where the grid is on screen right now. Read at the moment it is needed:
  // the grid scrolls and resizes, and a remembered rectangle is a wrong one.
  C.grid = function () {
    const cols = document.querySelector('.cal-cols');
    const scroll = document.querySelector('.cal-scroll');
    if (!cols || !scroll || C.ui.layout === 'list') return null;
    const rect = cols.getBoundingClientRect();
    const view = scroll.getBoundingClientRect();
    if (rect.width < 20) return null;
    const days = C.state.calendar.days;
    return {
      cols, scroll, rect, view, days,
      colWidth: rect.width / days.length,
      hh: C.hourHeight(),
      contains: (x, y) => x >= rect.left && x <= rect.right && y >= view.top && y <= view.bottom,
      dayAt: (x) => C.clamp(Math.floor((x - rect.left) / (rect.width / days.length)), 0, days.length - 1),
      minutesAt: (y) => (y - rect.top) / C.hourHeight() * 60,
    };
  };

  C.snap = function (minutes) {
    const step = Math.max(5, C.state.prefs.snapMinutes || 15);
    return Math.round(minutes / step) * step;
  };

  // ---- The first look, and zoom ------------------------------------------

  let scrolledFor = null;
  let listedFor = null;
  let drawnNarrow = null;
  C.afterCalendarRender = function () {
    if (C.ui.layout === 'list') return;
    // How many lines a month's days have room for, and whether the pane is a
    // narrow one, are known only once it is there to be measured.
    const weeks = document.querySelector('.month:not(.small) .month-weeks');
    if (weeks && weeks.clientHeight > 60) {
      const cell = weeks.firstElementChild;
      const fits = cell ? Math.floor((cell.clientHeight - HEAD) / LINE) : 4;
      if (fits !== C.ui.monthFits) { C.ui.monthFits = fits; C.invalidate(); }
    }
    const isNarrow = narrow();
    if (isNarrow !== drawnNarrow) { drawnNarrow = isNarrow; C.invalidate(); }

    // A month's list opens at the day that matters, and is then left alone.
    const list = document.querySelector('.month-list');
    if (!list) listedFor = null;
    else if (listedFor !== list && list.clientHeight > 0) {
      showPicked('auto');
      listedFor = list;
    }

    const scroll = document.querySelector('.cal-scroll');
    // Once per appearance: open an hour above the first block of the day, the
    // way the window always has.
    if (scroll && scrolledFor !== scroll && scroll.clientHeight > 0) {
      scroll.scrollTop = Math.max(0, C.state.calendar.openingHour * C.hourHeight() - 6);
      scrolledFor = scroll;
    }
  };
  // The panes change width over a fifth of a second, and a narrow one turns
  // wide somewhere along the way.
  document.addEventListener('transitionend', (event) => {
    if (event.target.classList && event.target.classList.contains('pane')) C.invalidate();
  });

  // Pinch, or ⌘-scroll, changes how tall an hour is — around the pointer, so
  // the time under it stays under it.
  let zoomSave = null;
  document.addEventListener('wheel', (event) => {
    if (!(event.ctrlKey || event.metaKey)) return;
    const scroll = event.target.closest && event.target.closest('.cal-scroll');
    if (!scroll) return;
    event.preventDefault();
    const before = C.hourHeight();
    const after = C.clamp(before * Math.exp(-event.deltaY * 0.01), 24, 200);
    if (after === before) return;
    const offset = event.clientY - scroll.getBoundingClientRect().top;
    const hoursAtPointer = (scroll.scrollTop + offset) / before;
    C.ui.hourHeight = after;
    C.render();
    scroll.scrollTop = hoursAtPointer * after - offset;
    clearTimeout(zoomSave);
    zoomSave = setTimeout(() => C.call('setHourHeight', { value: Math.round(after) }), 300);
  }, { passive: false });

  // ---- Actions -------------------------------------------------------------

  C.actions['cal-prev'] = () => C.call('calendar', { step: -1 });
  C.actions['cal-next'] = () => C.call('calendar', { step: 1 });
  C.actions['cal-today'] = () => {
    C.ui.calPicked = C.state.today;
    C.call('calendar', { today: true });
    if (C.state.calendar.month != null && inMonth(C.state.today)) { C.render(); showPicked('smooth'); }
    const scroll = document.querySelector('.cal-scroll');
    if (scroll) {
      const top = C.minutesInto(Date.now()) / 60 * C.hourHeight() - scroll.clientHeight / 3;
      scroll.scrollTo({ top: Math.max(0, top), behavior: 'smooth' });
    }
  };
  C.setScale = function (scale, anchor) {
    C.ui.scale = scale;
    C.ui.calAdd = null;
    if (C.remote) C.keepArrangement();
    C.call('calendar', anchor == null ? { scale } : { scale, anchor });
  };
  C.actions['cal-open-day'] = (node) => C.setScale('day', Number(node.dataset.day));
  C.actions['cal-pick'] = (node) => {
    const day = Number(node.dataset.day);
    // One of the days either side belongs to another month, and that is where
    // its list is.
    if (!inMonth(day)) return C.goToDay(day);
    C.ui.calPicked = day;
    C.render();
    showPicked('smooth');
  };
  C.goToDay = (day) => { C.ui.calPicked = day; return C.call('calendar', { anchor: day }); };
  // This month is today, so that going from it to a week is going to this one.
  const goToMonth = (month) => {
    C.ui.calPicked = null;
    return C.call('calendar', { anchor: sameMonth(month, C.state.today) ? C.state.today : month });
  };
  // What the calendar is at, for a page of a month to open on: a week across
  // the end of one is in the month today is in.
  const here = ({ days, month }) => (month != null ? month : (days.includes(C.state.today) ? C.state.today : days[0]));
  C.goToDate = function () {
    const title = document.querySelector('.cal-title');
    C.openDatePicker({ rect: title.getBoundingClientRect() }, {
      title: 'Go to Date', day: null, month: here(C.state.calendar),
      onChange: ({ day }) => { if (day != null) C.goToDay(day); },
    });
  };
  C.actions['cal-hours'] = () => {
    C.ui.hours = !C.ui.hours;
    C.render();
    C.keepArrangement('setHours', { value: C.ui.hours });
  };

  // ---- Typing a task onto a day -------------------------------------------

  C.actions['cal-add'] = (node) => {
    C.ui.calAdd = Number(node.dataset.day);
    // Under a small month the field goes with the picked day.
    if (node.closest('.month-list')) C.ui.calPicked = C.ui.calAdd;
    C.render();
    const field = document.querySelector(`.day-field[data-day="${C.ui.calAdd}"]`);
    if (field) field.focus();
  };
  // Typed is meant: going elsewhere with words in the field files them, and
  // only Escape throws them away.
  C.calAddFile = function (field) {
    const text = field.value.trim();
    field.value = '';
    if (!text) return;
    C.call('createTask', { text, day: Number(field.dataset.day), alone: C.ui.layout === 'calendar' })
      .catch(() => { field.value = text; });
  };
  C.calAddLeave = function (field) {
    C.calAddFile(field);
    if (C.ui.calAdd === Number(field.dataset.day)) { C.ui.calAdd = null; C.invalidate(); }
  };
  C.actions['cal-scale'] = (node) => C.setScale(node.dataset.scale);

  // A step of zoom from a button keeps the middle of what is showing in the
  // middle, there being no pointer to keep it under.
  C.zoomCalendar = function (by) {
    const scroll = document.querySelector('.cal-scroll');
    const before = C.hourHeight();
    const after = C.clamp(Math.round(before + by), 24, 200);
    if (!scroll || after === before) return;
    const middle = (scroll.scrollTop + scroll.clientHeight / 2) / before;
    // Kept here as well as sent: once the page has zoomed by itself its own
    // figure is the one it draws with, and a button that only told the app
    // would change nothing on screen.
    C.ui.hourHeight = after;
    C.render();
    scroll.scrollTop = middle * after - scroll.clientHeight / 2;
    C.call('setHourHeight', { value: after }).catch(() => {});
  };
  C.actions['cal-zoom'] = (node) => C.zoomCalendar(Number(node.dataset.by));

  // What a month's day had no room for. Each opens, as the ones showing do.
  C.actions['allday-more'] = (node) => {
    const index = Number(node.dataset.day);
    const from = `[data-dayhead="${index}"] .day-more`;
    const rest = itemsOn(index, true).slice(Number(node.dataset.shown));
    C.openMenu({ rect: node.getBoundingClientRect() }, rest.map((item) => ({
      label: (item.at ? shortTime(item.at) + '  ' : '') + item.title,
      color: item.color,
      action: () => {
        if (item.kind === 'event') {
          C.cardFrom(`e:${item.id}:${C.state.calendar.days[index]}`, from);
          C.openEvent(item.id, index, item.at);
          return;
        }
        C.cardFrom(item.id, from);
        C.select([item.id], item.id); C.call('inspect', { id: item.id });
      },
    })));
  };
  C.actions['cal-title-menu'] = (node) => {
    const calendar = C.state.calendar;
    const isMonth = calendar.month != null;
    // What still has a button of its own is not said again here.
    const folded = (selector) => {
      const button = document.querySelector(`.pane.cal ${selector}`);
      return !!button && !button.getClientRects().length;
    };
    const items = [
      folded('.cal-nav .text-btn') ? { label: 'Go to Today', hint: '⇧⌘T', action: () => C.actions['cal-today']() } : null,
      folded('.text-btn.hours') ? { label: 'Show Hours', checked: C.ui.hours || undefined, action: () => C.actions['cal-hours']() } : null,
      folded('.zoom') ? { label: 'Zoom In', action: () => C.zoomCalendar(8) } : null,
      folded('.zoom') ? { label: 'Zoom Out', action: () => C.zoomCalendar(-8) } : null,
    ].concat(!folded('.segmented.scales') ? [] : [{ separator: true }], !folded('.segmented.scales') ? [] : calendar.scales.map((scale) => ({
      label: scale.title, checked: scale.id === calendar.scale, action: () => C.setScale(scale.id),
    }))).filter(Boolean);

    C.openMenu({ rect: node.getBoundingClientRect() }, [{
      build: (row, close) => {
        const shown = C.showMonth(isMonth ? calendar.month : here(calendar), isMonth ? 'months' : 'days', isMonth);
        const within = calendar.days.length > 1 ? ' within' : ' on';
        const draw = () => {
          row.innerHTML = C.monthPage(shown, (ms) => {
            if (shown.view === 'months') return isMonth && ms === calendar.month ? ' on' : '';
            return calendar.days.includes(ms) ? within : '';
          });
        };
        row.addEventListener('click', (event) => {
          const day = event.target.closest('[data-day]');
          const month = isMonth && event.target.closest('[data-month]');
          if (day) { close(); C.goToDay(Number(day.dataset.day)); }
          else if (month) { close(); goToMonth(Number(month.dataset.month)); }
          else if (C.turnMonth(shown, event)) draw();
        });
        draw();
      },
    }].concat(items.length && !items[0].separator ? [{ separator: true }] : [], items));
  };
  C.actions['connect-calendar'] = () => C.call('connectCalendar');

  C.blockMenu = function (node, event) {
    const id = node.dataset.block;
    const taskID = node.dataset.task;
    const task = C.findTask(taskID);
    C.openMenu({ x: event.clientX, y: event.clientY }, [
      { label: 'Show Details', action: () => C.call('inspect', { id: taskID }) },
      { label: task && task.running ? 'Stop Timer' : 'Start Timer', action: () => C.call('toggleTimer', { id: taskID }) },
      { separator: true },
      {
        label: 'Duration',
        children: [15, 30, 45, 60, 90, 120].map((minutes) => ({
          label: C.duration(minutes), action: () => C.call('setBlockDuration', { id, minutes }),
        })),
      },
      { separator: true },
      { label: 'Unschedule', hint: '⌫', action: () => C.call('deleteBlock', { id }) },
    ]);
  };

  // A session on the grid is a record, not a plan: it cannot be moved, but it
  // can be opened, stopped and thrown away.
  C.sessionMenu = function (node, event) {
    const entry = C.state.calendar.entries.find((item) => item.kind === 'session' && item.id === node.dataset.session);
    if (!entry) return;
    C.openMenu({ x: event.clientX, y: event.clientY }, [
      { label: 'Show Details', action: () => C.call('inspect', { id: entry.taskID }) },
      entry.running ? { label: 'Stop Timer', action: () => C.call('stopTimer', { id: entry.taskID }) } : null,
      { separator: true },
      { label: 'Delete Entry', danger: true, action: () => C.call('deleteProgress', { entry: entry.id }) },
    ]);
  };

  // The now-line moves by itself.
  setInterval(() => { if (C.state && !C.dragging) C.invalidate(); }, 30000);
})();
