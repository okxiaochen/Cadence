// The calendar: day headings with an all-day lane, and a time grid under them.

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
    return `<div class="entry busy${density(height)}" data-key="e:${esc(event.id)}:${event.start}" title="${esc(event.title)}" `
      + `style="--c:${esc(event.color)};top:${top.toFixed(1)}px;height:${height.toFixed(1)}px;left:2px;right:2px">`
      + `<div class="entry-title">${esc(event.title)}</div></div>`;
  }

  function dayHead(day, index, calendar) {
    const date = new Date(day);
    const weekday = date.getDay();
    const lane = calendar.allDay[index] || { events: [], tasks: [] };
    const isToday = day === C.state.today;
    const drop = C.dragTarget && C.dragTarget.kind === 'allday' && C.dragTarget.day === index;

    const chips = [];
    for (const task of lane.tasks) {
      const lifted = C.dragging && C.dragging.kind === 'task' && C.dragging.ids.includes(task.id);
      chips.push(`<div class="allday-chip task${task.done ? ' done' : ''}${C.ui.selection.includes(task.id) ? ' selected' : ''}${lifted ? ' lifted' : ''}" `
        + `data-key="t:${esc(task.id)}" data-allday-task="${esc(task.id)}" style="--c:${esc(task.color)}" title="${esc(task.title)}">`
        + `<span>${esc(task.title)}</span></div>`);
    }
    for (const event of lane.events) {
      chips.push(`<div class="allday-chip event" data-key="e:${esc(event.id)}" style="--c:${esc(event.color)}" title="${esc(event.title)}">`
        + `<span>${esc(event.title)}</span></div>`);
    }
    const limit = 3;
    const shown = chips.length > limit ? chips.slice(0, limit - 1) : chips;
    const more = chips.length - shown.length;

    return `<div class="dayhead${isToday ? ' today' : ''}${weekday === 0 || weekday === 6 ? ' weekend' : ''}${drop ? ' drop' : ''}" `
      + `data-key="d:${index}" data-dayhead="${index}">`
      + `<div class="dayhead-date"><span class="dow">${esc(C.weekday(day))}</span><span class="num">${date.getDate()}</span></div>`
      + `<div class="allday">${shown.join('')}${more ? `<button class="allday-more" data-key="more" data-action="allday-more" data-day="${index}" title="Show the rest of this day">${more} more</button>` : ''}</div>`
      + `</div>`;
  }

  // The range in as few characters as say it: no year while it is this one,
  // the month once when both ends share it.
  function compactTitle(calendar) {
    const days = calendar.days;
    const first = new Date(days[0]);
    const last = new Date(days[days.length - 1]);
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

    let columns = '';
    for (let index = 0; index < count; index += 1) {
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
      + `<header class="pane-head" data-chrome>`
      + (isFirst && !C.sidebarDocked() ? `<button class="icon-btn" data-action="toggle-sidebar" title="Show sidebar (⌃⌘S)">${C.icon('sidebar')}</button>` : '')
      // In a narrow pane the title is also the way to the scales and to
      // today, which have lost their own buttons to make room for it.
      + `<button class="cal-title" data-action="cal-title-menu" title="${esc(calendar.title)}"><span class="long">${esc(calendar.title)}</span>`
      + `<span class="short">${esc(compactTitle(calendar))}</span>${C.icon('chevronDown', 12)}</button>`
      + `<span class="spacer"></span>`
      + `<div class="cal-nav">`
      + `<button class="icon-btn" data-action="cal-prev" title="Previous (⌥←)">${C.icon('chevronLeft')}</button>`
      + `<button class="text-btn" data-action="cal-today" title="Jump to today (⇧⌘T)">Today</button>`
      + `<button class="icon-btn" data-action="cal-next" title="Next (⌥→)">${C.icon('chevronRight')}</button>`
      + `</div>`
      + `<div class="zoom">`
      + `<button class="icon-btn" data-action="cal-zoom" data-by="-8" title="Zoom out"${hh <= 24 ? ' disabled' : ''}>${C.icon('minus', 14)}</button>`
      + `<button class="icon-btn" data-action="cal-zoom" data-by="8" title="Zoom in"${hh >= 200 ? ' disabled' : ''}>${C.icon('plus', 14)}</button>`
      + `</div>`
      + `<div class="segmented scales">${calendar.scales.map((scale) => (
        `<button class="${scale.id === calendar.scale ? 'on' : ''}" data-action="cal-scale" data-scale="${esc(scale.id)}">${esc(scale.title)}</button>`)).join('')}</div>`
      + (isLast ? C.layoutSwitch() : '')
      + `</header>`
      + `<div class="cal-top"><div class="cal-gutter"></div>`
      + `<div class="dayheads">${calendar.days.map((day, index) => dayHead(day, index, calendar)).join('')}</div></div>`
      + banner
      + `<div class="cal-scroll" data-key="scroll">`
      + `<div class="cal-body" style="height:${24 * hh}px;--hh:${hh}px">`
      + `<div class="cal-gutter">${hours}</div>`
      + `<div class="cal-cols">${columns}${nowLine}<div class="cal-overlay" data-key="overlay" data-manual></div></div>`
      + `</div></div>`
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
  C.afterCalendarRender = function () {
    const scroll = document.querySelector('.cal-scroll');
    if (!scroll || C.ui.layout === 'list') return;
    // Once per appearance: open an hour above the first block of the day, the
    // way the window always has.
    if (scrolledFor !== 'done' && scroll.clientHeight > 0) {
      scroll.scrollTop = Math.max(0, C.state.calendar.openingHour * C.hourHeight() - 6);
      scrolledFor = 'done';
    }
  };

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
    C.call('calendar', { today: true });
    const scroll = document.querySelector('.cal-scroll');
    if (scroll) {
      const top = C.minutesInto(Date.now()) / 60 * C.hourHeight() - scroll.clientHeight / 3;
      scroll.scrollTo({ top: Math.max(0, top), behavior: 'smooth' });
    }
  };
  C.setScale = function (scale) {
    C.ui.scale = scale;
    if (C.remote) C.keepArrangement();
    C.call('calendar', { scale });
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

  // The days the lane had no room for. Each opens, as the ones showing do.
  C.actions['allday-more'] = (node) => {
    const lane = C.state.calendar.allDay[Number(node.dataset.day)] || { events: [], tasks: [] };
    const all = lane.tasks.map((task) => ({ label: task.title, color: task.color, action: () => { C.select([task.id], task.id); C.call('inspect', { id: task.id }); } }))
      .concat(lane.events.map((event) => ({ label: event.title, color: event.color, disabled: true })));
    C.openMenu({ rect: node.getBoundingClientRect() }, all.slice(2));
  };
  C.actions['cal-title-menu'] = (node) => {
    const calendar = C.state.calendar;
    C.openMenu({ rect: node.getBoundingClientRect() }, [
      { label: 'Go to Today', hint: '⇧⌘T', action: () => C.actions['cal-today']() },
      { label: 'Zoom In', action: () => C.zoomCalendar(8) },
      { label: 'Zoom Out', action: () => C.zoomCalendar(-8) },
      { separator: true },
    ].concat(calendar.scales.map((scale) => ({
      label: scale.title, checked: scale.id === calendar.scale, action: () => C.setScale(scale.id),
    }))));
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
