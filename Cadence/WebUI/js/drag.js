// Everything that is done by holding the mouse down and moving it.
//
// Pointer events rather than the browser's drag-and-drop: that API hands the
// drawing of the thing being dragged to the system and says nothing useful
// about where it is until it is dropped. Here the page knows the pointer's
// position on every move, so it can show the block where it will land, at the
// time it will get, before the button is released.
//
// Three globals are read by the render functions:
//   C.dragging    what is in the air       {kind:'task', ids, …} | {kind:'block', id, mode, …}
//   C.dragTarget  what it is over          {kind:'grid'|'allday'|'list'|'row'|'section'|'unschedule', …}
//   C.settling    a drop waiting for the state that confirms it

(function () {
  const THRESHOLD = 4;
  const EDGE = 44;
  // A finger does two things with a row that a mouse does with two different
  // gestures: it scrolls the list, and it picks the row up. Which one is
  // decided by waiting. Held still for this long, it is a pick-up; moved
  // before then, it was a scroll and the browser is left to do it.
  const HOLD = 320;
  const SLOP = 9;

  let press = null;
  let last = { x: 0, y: 0 };
  let chip = null;
  let scrollFrame = 0;

  C.dragging = null;
  C.dragTarget = null;
  C.settling = null;

  const overlay = () => document.querySelector('.cal-overlay');
  const app = () => document.getElementById('app');

  // ---- Press ---------------------------------------------------------------

  document.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || C.swallowClick) return;
    const target = event.target;

    // A sidebar lying over the content goes back as soon as the content is
    // what is wanted.
    if (C.ui.sidebarOver && !target.closest('.sidebar, .menu, [data-action="toggle-sidebar"]')) {
      C.ui.sidebarOver = false;
      C.invalidate();
    }

    const touch = event.pointerType === 'touch';
    clearTimeout(menuTimer);

    const handle = target.closest('[data-resize]');
    if (handle) return beginPane(handle.dataset.resize, event);

    if (target.closest('.sidebar')) C.ui.focusArea = 'sidebar';

    if (target.closest('.entry-row[data-entry]') && touch) holdForMenu(target.closest('.entry-row'), event);
    if (target.closest('input, textarea, button, a, .menu, .detail')) return;

    const block = target.closest('.entry.block');
    if (block) {
      C.ui.focusArea = 'calendar';
      const entry = C.state.calendar.entries.find((item) => item.kind === 'block' && item.id === block.dataset.block);
      const grid = C.grid();
      if (!entry || !grid) return;
      const choose = () => C.selectBlock(entry.id, entry.taskID);
      if (!touch) choose();
      const grip = target.closest('[data-grip]');
      press = {
        kind: 'block',
        mode: grip ? grip.dataset.grip : 'move',
        entry,
        // How far into the block it was picked up, so it does not jump to put
        // its top under the pointer.
        grab: grid.minutesAt(event.clientY) - C.minutesInto(entry.start),
        x: event.clientX, y: event.clientY, pointerId: event.pointerId,
      };
      press.opens = entry.taskID;
      if (touch) hold(choose, entry.taskID);
      return;
    }

    const session = target.closest('[data-session]');
    if (session) { C.ui.focusArea = 'calendar'; if (touch) holdForMenu(session, event); return; }

    const allDay = target.closest('[data-allday-task]');
    if (allDay) {
      C.ui.focusArea = 'list';
      const id = allDay.dataset.alldayTask;
      const choose = () => C.select([id], id);
      if (!touch) choose();
      press = taskPress([id], allDay.querySelector('.name').textContent, event);
      // The day it is on already: let go there, and nothing was asked for.
      press.day = Number(allDay.closest('[data-dayhead]').dataset.dayhead);
      press.opens = id;
      if (touch) hold(choose, id);
      return;
    }

    const row = target.closest('.row[data-id]');
    if (row) {
      C.ui.focusArea = 'list';
      const id = row.dataset.id;
      if (touch) {
        // Nothing is selected by a finger landing: it may be on its way
        // somewhere else. One row, chosen when the press turns out to be one.
        press = taskPress([id], (C.findTask(id) || {}).title || '', event);
        press.fromRow = true;
        hold(() => C.select([id], id), id);
        return;
      }
      const collapseOnRelease = C.pressRow(id, event);
      const ids = C.ui.selection.includes(id)
        ? C.visibleRowIDs().filter((other, index, all) => C.ui.selection.includes(other) && all.indexOf(other) === index)
        : [id];
      press = taskPress(ids.length ? ids : [id], (C.findTask(id) || {}).title || '', event);
      press.collapseTo = collapseOnRelease ? id : null;
      press.fromRow = true;
      return;
    }

    if (touch) {
      const item = target.closest('.sb-item[data-menu]');
      if (item) holdForMenu(item, event);
      // And a finger on nothing is scrolling, not letting go of a selection.
      return;
    }

    // A press on nothing: let go of whatever was selected there.
    if (target.closest('.list-scroll')) { C.ui.focusArea = 'list'; C.select([], null); }
    else if (target.closest('.month, .cal-board')) { C.ui.focusArea = 'calendar'; C.select([], null); }
    else if (target.closest('.cal-scroll')) { C.ui.focusArea = 'calendar'; C.selectBlock(null); }
  });

  // ---- A finger ------------------------------------------------------------

  // Arms the press that has just been recorded. `choose` selects what is
  // under the finger and is run once it is known what the finger meant: at
  // the end of the wait if it stayed, on release if it was a tap.
  function hold(choose, taskID) {
    const pressed = press;
    pressed.touch = true;
    pressed.choose = choose;
    pressed.taskID = taskID;
    pressed.timer = setTimeout(() => {
      if (press !== pressed) return;
      pressed.armed = true;
      choose();
      last = { x: pressed.x, y: pressed.y };
      begin();
      update();
    }, HOLD);
  }

  // What a right click is for a mouse. Only where nothing can be picked up —
  // a finger held on a row is carrying it, and the row's own buttons and its
  // panel do what its menu would.
  let menuTimer = 0;
  let menuFrom = null;
  function holdForMenu(node, event) {
    menuFrom = { x: event.clientX, y: event.clientY };
    const at = { bubbles: true, cancelable: true, clientX: event.clientX, clientY: event.clientY };
    menuTimer = setTimeout(() => {
      menuTimer = 0;
      if (!node.isConnected) return;
      // The finger coming up is not a press on whatever the menu put there.
      C.swallowClick = true;
      const release = () => setTimeout(() => { C.swallowClick = false; }, 0);
      document.addEventListener('pointerup', release, { once: true });
      document.addEventListener('pointercancel', release, { once: true });
      node.dispatchEvent(new MouseEvent('contextmenu', at));
    }, 500);
  }

  // Once something is in the air the page has to stay where it is. Said to
  // the touch itself, and not as a style on the rows: a style would stop the
  // list scrolling under a finger that only ever wanted to scroll.
  document.addEventListener('touchmove', (event) => {
    if ((C.dragging || pane) && event.cancelable) event.preventDefault();
  }, { passive: false });

  function taskPress(ids, title, event) {
    const first = C.findTask(ids[0]);
    const minutes = first && first.block
      ? Math.round((first.block.end - first.block.start) / C.MIN)
      : (first && first.estimate) || C.state.prefs.defaultEstimate;
    return {
      kind: 'task', ids, title, minutes,
      color: first && first.project ? first.project.color : '',
      x: event.clientX, y: event.clientY, pointerId: event.pointerId,
    };
  }

  C.selectBlock = function (id, taskID) {
    if (C.ui.selectedBlock === (id || null)) return;
    C.ui.selectedBlock = id || null;
    C.invalidate();
    C.call('selectBlock', id ? { id } : {}).catch(() => {});
    // An open panel follows what is selected, on the grid as in the list.
    if (id && taskID && C.state.detail && C.state.detail.id !== taskID) C.call('inspect', { id: taskID });
  };

  // ---- Move ----------------------------------------------------------------

  document.addEventListener('pointermove', (event) => {
    if (menuTimer && Math.hypot(event.clientX - menuFrom.x, event.clientY - menuFrom.y) > SLOP) {
      clearTimeout(menuTimer);
      menuTimer = 0;
    }
    if (pane) return movePane(event);
    if (!press) return;
    if (press.touch && !press.armed) {
      // It moved before the wait was over: a scroll, and the browser's.
      if (Math.hypot(event.clientX - press.x, event.clientY - press.y) > SLOP) {
        clearTimeout(press.timer);
        press = null;
      }
      return;
    }
    last = { x: event.clientX, y: event.clientY };
    if (!C.dragging) {
      if (Math.hypot(event.clientX - press.x, event.clientY - press.y) < THRESHOLD) return;
      begin();
    }
    update();
  });

  function begin() {
    if (press.kind === 'task') {
      C.dragging = { kind: 'task', ids: press.ids, title: press.title, minutes: press.minutes, color: press.color, grab: 0, day: press.day };
    } else {
      const entry = press.entry;
      C.dragging = {
        kind: 'block', id: entry.id, taskID: entry.taskID, mode: press.mode, entry,
        title: entry.title, color: entry.color,
        minutes: Math.round((entry.end - entry.start) / C.MIN),
        grab: press.mode === 'move' ? press.grab : 0,
      };
    }
    document.body.classList.add('dragging');
    if (C.dragging.mode && C.dragging.mode !== 'move') document.body.classList.add('resizing-block');
    try { document.body.setPointerCapture(press.pointerId); } catch (_) { /* a scripted pointer has nothing to capture */ }

    chip = document.createElement('div');
    chip.className = 'drag-chip faint';
    chip.textContent = C.dragging.title || 'Task';
    if (C.dragging.kind === 'task' && C.dragging.ids.length > 1) {
      const badge = document.createElement('span');
      badge.className = 'badge';
      badge.textContent = C.dragging.ids.length;
      chip.appendChild(badge);
    }
    document.getElementById('layer').appendChild(chip);

    C.invalidate();
    scrollFrame = requestAnimationFrame(autoScroll);
  }

  function update() {
    const dragging = C.dragging;
    if (!dragging) return;
    const { x, y } = last;
    const grid = C.grid();
    let target = null;

    if (dragging.kind === 'block' && dragging.mode !== 'move') {
      // An edge moves only along its own day: pulled sideways it must not
      // leave a block that starts on one day and ends on another.
      if (grid) {
        const entry = dragging.entry;
        const least = Math.max(5, C.state.prefs.snapMinutes || 15);
        let start = C.minutesInto(entry.start);
        let end = start + (entry.end - entry.start) / C.MIN;
        const at = C.clamp(C.snap(grid.minutesAt(y)), 0, 1440);
        if (dragging.mode === 'start') start = Math.min(at, end - least);
        else end = Math.max(at, start + least);
        target = { kind: 'grid', day: entry.day, start, end };
      }
    } else if (grid && grid.contains(x, y)) {
      const start = C.clamp(C.snap(grid.minutesAt(y) - dragging.grab), 0, 1440 - dragging.minutes);
      target = { kind: 'grid', day: grid.dayAt(x), start, end: start + dragging.minutes };
    } else {
      const under = document.elementFromPoint(x, y);
      const head = under && under.closest('[data-dayhead]');
      if (head) {
        target = { kind: 'allday', day: Number(head.dataset.dayhead) };
      } else if (under && dragging.kind === 'task') {
        const list = under.closest('.sb-item[data-list]');
        const row = under.closest('.row[data-id]');
        const sectionHead = under.closest('[data-section-head][data-day]');
        if (list && list.dataset.list === 'smart.review') {
          target = null;
        } else if (list) {
          target = { kind: 'list', key: list.dataset.list };
        } else if (row && C.state.query.sort === 'manual' && !dragging.ids.includes(row.dataset.id)
          // Beside a subtask is under that subtask's parent — which is how
          // subtasks are put in order, and how a task becomes one. A task
          // cannot be put under itself.
          && !dragging.ids.includes(row.dataset.parent)) {
          const rect = row.getBoundingClientRect();
          target = {
            kind: 'row', id: row.dataset.id, section: row.dataset.section,
            after: y > rect.top + rect.height / 2,
            day: row.dataset.day && !row.dataset.parent ? Number(row.dataset.day) : null,
          };
        } else if (sectionHead) {
          target = { kind: 'section', id: sectionHead.dataset.sectionHead, day: Number(sectionHead.dataset.day) };
        }
      } else if (under && dragging.kind === 'block' && under.closest('.pane.list, .sidebar')) {
        target = { kind: 'unschedule' };
      }
    }

    const key = (t) => (!t ? '' : t.kind === 'grid' ? 'grid' : JSON.stringify(t));
    const changed = key(target) !== key(C.dragTarget);
    C.dragTarget = target;
    if (changed) C.invalidate();
    draw();
  }

  // The parts of a drag that follow the pointer are drawn straight into the
  // DOM, not through a render: they change on every mouse move.
  function draw() {
    const dragging = C.dragging;
    const target = C.dragTarget;
    const layer = overlay();
    const onGrid = target && target.kind === 'grid';

    if (chip) {
      chip.style.transform = `translate(${last.x + 12}px, ${last.y + 14}px)`;
      chip.classList.toggle('faint', !!onGrid);
    }
    if (!layer) return;
    if (!onGrid) { layer.innerHTML = ''; return; }
    layer.innerHTML = ghostHTML(dragging, target);
  }

  function ghostHTML(dragging, target, settled) {
    const grid = C.grid();
    if (!grid) return '';
    const hh = grid.hh;
    const count = grid.days.length;
    const top = target.start / 60 * hh;
    const height = Math.max(3, (target.end - target.start) / 60 * hh - 1);
    const day = grid.days[target.day];
    const start = C.atMinutes(day, target.start);
    const end = C.atMinutes(day, target.end);
    let size = height < 15 ? ' tiny' : (height < 30 ? ' short' : '');
    // Too narrow for the times: they go on a tag above the block, turned to
    // whichever side keeps them on the grid and in view.
    if (grid.colWidth < 132) {
      size = ' narrow';
      if ((count - target.day) * grid.colWidth < 150) size += ' flip';
      if (top - grid.scroll.scrollTop < 28) size += ' under';
    }
    const color = C.esc(dragging.color || 'var(--accent)');
    const resizing = dragging.kind === 'block' && dragging.mode !== 'move';
    const label = C.timeRange(start, end) + (resizing ? ` · ${C.duration(target.end - target.start)}` : '');
    // The margin label reads out whichever edge is moving.
    const guideAt = resizing && dragging.mode === 'end' ? target.end : target.start;
    const guideTime = resizing && dragging.mode === 'end' ? end : start;

    // A line across to the hours, so the edge can be read against them. It
    // carries a time only while an edge is being pulled: then it is the one
    // place that says where that edge is. For a move the block's own label
    // has already said when it starts.
    return (settled ? '' : `<div class="guide" style="--c:${color};top:${(guideAt / 60 * hh).toFixed(1)}px">`
      + `${resizing ? `<em>${C.esc(C.time(guideTime))}</em>` : ''}</div>`)
      + `<div class="ghost${size}${settled ? ' settled' : ''}" style="--c:${color};top:${top.toFixed(1)}px;height:${height.toFixed(1)}px;`
      + `left:calc(${(target.day / count * 100).toFixed(4)}% + 2px);width:calc(${(100 / count).toFixed(4)}% - 4px)">`
      + `<b>${C.esc(label)}</b><span>${C.esc(dragging.title)}</span></div>`;
  }

  // Holding something near the top or bottom of the grid scrolls it, faster
  // the closer to the edge.
  function autoScroll() {
    scrollFrame = 0;
    if (!C.dragging) return;
    const grid = C.grid();
    if (grid && last.x >= grid.rect.left && last.x <= grid.rect.right) {
      const fromTop = last.y - grid.view.top;
      const fromBottom = grid.view.bottom - last.y;
      let speed = 0;
      if (fromTop < EDGE && fromTop > -40) speed = -Math.ceil((EDGE - Math.max(0, fromTop)) / 3);
      else if (fromBottom < EDGE && fromBottom > -40) speed = Math.ceil((EDGE - Math.max(0, fromBottom)) / 3);
      if (speed) {
        const before = grid.scroll.scrollTop;
        grid.scroll.scrollTop = before + speed;
        if (grid.scroll.scrollTop !== before) update();
      }
    }
    scrollFrame = requestAnimationFrame(autoScroll);
  }

  // ---- Release -------------------------------------------------------------

  document.addEventListener('pointerup', (event) => {
    clearTimeout(menuTimer);
    menuTimer = 0;
    if (pane) return endPane();
    if (!press) return;
    const pressed = press;
    press = null;
    clearTimeout(pressed.timer);

    if (pressed.touch && !pressed.armed) {
      // A tap. With a mouse one click selects and a second opens; a finger
      // has no hover to find the row's buttons with and no double click
      // worth relying on, so a tap is both.
      pressed.choose();
      if (pressed.taskID) C.call('inspect', { id: pressed.taskID }).catch(() => {});
      return;
    }

    if (!C.dragging) {
      if (pressed.collapseTo) C.select([pressed.collapseTo], pressed.collapseTo);
      // In the calendar one press opens, as it does in the system's. In the
      // list it selects: rows are picked several at a time.
      if (pressed.opens) C.call('inspect', { id: pressed.opens }).catch(() => {});
      return;
    }

    last = { x: event.clientX, y: event.clientY };
    update();
    const dragging = C.dragging;
    const target = C.dragTarget;
    finish();
    // The click that follows this release belongs to the drag, not to
    // whatever the pointer happens to be over.
    C.swallowClick = true;
    setTimeout(() => { C.swallowClick = false; }, 0);
    if (target) drop(dragging, target);
  });

  document.addEventListener('pointercancel', cancel);
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && (C.dragging || pane)) {
      event.preventDefault();
      event.stopPropagation();
      cancel();
    }
  }, true);
  window.addEventListener('blur', cancel);

  function cancel() {
    clearTimeout(menuTimer);
    menuTimer = 0;
    if (pane) endPane();
    if (press) clearTimeout(press.timer);
    press = null;
    if (C.dragging) finish();
  }

  function finish() {
    C.dragging = null;
    C.dragTarget = null;
    document.body.classList.remove('dragging', 'resizing-block');
    if (chip) { chip.remove(); chip = null; }
    if (scrollFrame) { cancelAnimationFrame(scrollFrame); scrollFrame = 0; }
    const layer = overlay();
    if (layer) layer.innerHTML = '';
    C.invalidate();
  }

  function drop(dragging, target) {
    const days = C.state.calendar.days;

    if (target.kind === 'grid') {
      const start = C.atMinutes(days[target.day], target.start);
      const end = C.atMinutes(days[target.day], target.end);
      if (dragging.kind === 'block') {
        if (start === dragging.entry.start && end === dragging.entry.end) return;
        settle(dragging, target, dragging.id);
        C.call('setBlockInterval', { id: dragging.id, start, end, kind: dragging.mode === 'move' ? 'move' : 'resize' })
          .catch(unsettle);
      } else {
        settle(dragging, target, null);
        C.call('schedule', { ids: dragging.ids, start }).catch(unsettle);
      }
      return;
    }

    if (target.kind === 'allday') {
      if (target.day === dragging.day) return;
      const ids = dragging.kind === 'block' ? [dragging.taskID] : dragging.ids;
      // Above the hours is the place for what has none. With no hours on show
      // a day is only a day, and a thing at ten is still at ten.
      if (C.hasGrid()) C.call('setWhen', { ids, date: days[target.day], time: false });
      else C.call('moveToDay', { ids, day: days[target.day] });
    } else if (target.kind === 'unschedule') {
      C.call('deleteBlock', { id: dragging.id });
    } else if (target.kind === 'list') {
      C.call('dropOnList', { key: target.key, ids: dragging.ids });
    } else if (target.kind === 'section') {
      C.call('moveToDay', { ids: dragging.ids, day: target.day });
    } else if (target.kind === 'row') {
      const args = { ids: dragging.ids, target: target.id, after: target.after };
      if (target.day) args.day = target.day;
      C.call('reorder', args);
    }
  }

  // Between the release and the state that confirms it, the ghost stays where
  // it was dropped. Without this the block shows at its old time for a frame
  // and then moves, which reads as the drop having missed.
  function settle(dragging, target, blockID) {
    const layer = overlay();
    if (layer) layer.innerHTML = ghostHTML(dragging, target, true);
    clearTimeout(C.settling && C.settling.timer);
    C.settling = {
      id: blockID,
      version: C.state.version,
      timer: setTimeout(unsettle, 1500),
    };
    C.invalidate();
  }

  function unsettle() {
    if (!C.settling) return;
    clearTimeout(C.settling.timer);
    C.settled = C.settling.id;
    C.settling = null;
    const layer = overlay();
    if (layer) layer.innerHTML = '';
    C.invalidate();
  }

  C.stateArrivedForDrag = function () {
    if (C.settling && C.state.version > C.settling.version) unsettle();
  };

  // ---- Pane edges ----------------------------------------------------------

  let pane = null;

  function beginPane(which, event) {
    event.preventDefault();
    pane = { which, x: event.clientX, start: { ...C.ui.sizes } };
    document.body.classList.add('resizing');
    try { document.body.setPointerCapture(event.pointerId); } catch (_) { /* scripted */ }
  }

  function movePane(event) {
    const delta = event.clientX - pane.x;
    const sizes = C.ui.sizes;
    if (pane.which === 'sidebar') {
      sizes.sidebar = C.clamp(pane.start.sidebar + delta, 176, 340);
    } else {
      const main = document.querySelector('.main');
      const room = main ? main.clientWidth : 900;
      sizes.list = C.clamp(pane.start.list + delta, 280, Math.max(280, room - 340));
    }
    C.applySizes();
  }

  function endPane() {
    pane = null;
    document.body.classList.remove('resizing');
    C.saveSizes();
    C.reportChrome();
  }
})();
