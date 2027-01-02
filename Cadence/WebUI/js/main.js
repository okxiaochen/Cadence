// Puts the parts together: the shell they sit in, the events they share, and
// the keyboard.

(function () {
  const root = document.getElementById('app');

  const layouts = [
    { id: 'list', icon: 'list', title: 'List' },
    { id: 'split', icon: 'split', title: 'List and calendar' },
    { id: 'calendar', icon: 'calendar', title: 'Calendar' },
  ];

  // Lives at the end of whichever pane is rightmost, so it is always in the
  // window's top corner and never moves when the layout does.
  C.layoutSwitch = function () {
    const shown = C.phone() ? layouts.filter((layout) => layout.id !== 'split') : layouts;
    return `<div class="segmented layout-switch">${shown.map((layout) => (
      `<button class="${C.ui.layout === layout.id ? 'on' : ''}" data-action="set-layout" data-layout="${layout.id}" title="${layout.title}">${C.icon(layout.icon, 15)}</button>`)).join('')}</div>`;
  };

  // What each layout needs across, before anything in it is cut off.
  const NEEDS = { split: 640, list: 320, calendar: 400 };
  const LIST_MIN = 280;
  const CAL_MIN = 360;

  // A window too narrow for the sidebar and the layout together gives up the
  // sidebar, not the layout: the alternative was a calendar pane clipped at
  // its edge with the layout switch cut off along with it — no way back from
  // the keyboard-less. The sidebar is still wanted (and remembered as on); it
  // comes out over the content when asked for and goes back when used.
  C.squeezed = function () {
    if (C.phone()) return true;
    return C.ui.sidebar && innerWidth - C.ui.sizes.sidebar < NEEDS[C.ui.layout];
  };
  // Whether the sidebar is taking up room beside the content right now.
  C.sidebarDocked = () => C.ui.sidebar && !C.squeezed();

  // The sidebar's own width is for beside the content. Over a phone's it is
  // most of the screen, leaving enough of what is under it to put it away by.
  const sidebarWidth = () => (C.phone() ? Math.min(300, innerWidth - 72) : C.ui.sizes.sidebar);

  C.applySizes = function () {
    const room = innerWidth - (C.sidebarDocked() ? C.ui.sizes.sidebar : 0);
    // The list keeps the width it was given until that would starve the
    // calendar, and then gives way to it.
    const list = C.ui.layout === 'split'
      ? C.clamp(C.ui.sizes.list, LIST_MIN, Math.max(LIST_MIN, room - CAL_MIN - 1))
      : C.ui.sizes.list;
    root.style.setProperty('--sidebar-w', sidebarWidth() + 'px');
    root.style.setProperty('--list-w', list + 'px');
  };

  C.render = function () {
    if (!C.state) return;
    const ui = C.ui;
    document.documentElement.classList.toggle('phone', C.phone());
    if (C.phone() && ui.layout === 'split') ui.layout = 'list';

    const classes = ['layout-' + ui.layout];
    const squeezed = C.squeezed();
    if (!squeezed) ui.sidebarOver = false;
    if (!ui.sidebar || squeezed) classes.push('sidebar-hidden');
    if (squeezed) classes.push('sidebar-squeezed');
    if (ui.sidebarOver) classes.push('sidebar-over');
    if (ui.fullscreen) classes.push('fullscreen');
    // An event that is no longer on the calendar is let go of while drawing.
    const detail = C.renderDetail();
    if (C.cardOpen()) classes.push('detail-open');
    root.className = classes.join(' ');
    C.applySizes();

    // Both panes are always in the document, so switching layout is a change
    // of width that can be animated, not one view replacing another.
    const listFirst = ui.layout !== 'calendar';
    const html = C.renderSidebar()
      + `<main class="main" data-key="main">`
      + C.renderList(listFirst, ui.layout === 'list')
      + `<div class="split-handle" data-key="handle" data-resize="split"></div>`
      + C.renderCalendar(!listFirst, ui.layout !== 'list')
      + `</main>`
      + detail;

    C.morph(root, html);
    C.afterCalendarRender();
    C.fitTextAreas();
    C.placeCard();
    if (C.settled !== undefined && C.settled !== null) {
      // One render with the dropped block's transition off, then back on.
      C.settled = null;
      requestAnimationFrame(C.invalidate);
    }
    C.reportChrome();
  };

  let detailWas = null;
  C.onState = function () {
    // A task opened from anywhere else takes the place of an event.
    const detail = C.state.detail ? C.state.detail.id : null;
    if (detail && detail !== detailWas) C.ui.event = null;
    detailWas = detail;
    C.stateArrivedForDrag();
  };

  // ---- Which parts of the page are window chrome ---------------------------

  let reported = '';
  C.reportChrome = function () {
    if (!C.inApp) return;
    const box = (node) => {
      const r = node.getBoundingClientRect();
      return [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)];
    };
    const drag = [];
    const solid = [];
    for (const bar of document.querySelectorAll('[data-chrome]')) {
      const rect = box(bar);
      if (rect[2] < 2) continue;
      drag.push(rect);
      for (const control of bar.querySelectorAll('button, input, .segmented')) {
        // A title that is only a button in a narrow pane is, in a wide one,
        // as good a place to drag the window by as the space beside it.
        if (getComputedStyle(control).pointerEvents === 'none') continue;
        const rect = box(control);
        if (rect[2] > 0) solid.push(rect);
      }
    }
    for (const handle of document.querySelectorAll('[data-resize]')) solid.push(box(handle).map((v, i) => (i === 0 ? v - 4 : i === 2 ? v + 8 : v)));
    // The card can lie over a header, and there it is not the header.
    if (C.cardRect()) solid.push(C.cardRect());
    const message = JSON.stringify({ drag, solid });
    if (message === reported) return;
    reported = message;
    window.webkit.messageHandlers.cadence.postMessage({ action: 'window.regions', args: { drag, solid } });
  };
  window.addEventListener('resize', () => { C.invalidate(); });
  root.addEventListener('transitionend', (event) => {
    if (event.propertyName === 'flex-basis' || event.propertyName === 'margin-left' || event.propertyName === 'transform') {
      C.placeCard();
      C.reportChrome();
    }
  });

  // ---- Clicks --------------------------------------------------------------

  C.actions['set-layout'] = (node) => {
    C.ui.layout = node.dataset.layout;
    C.render();
    C.keepArrangement('setLayout', { value: C.ui.layout });
  };

  document.addEventListener('click', (event) => {
    if (C.swallowClick) { event.stopPropagation(); event.preventDefault(); return; }
    const node = event.target.closest('[data-action]');
    if (node && !node.closest('.menu')) {
      const action = C.actions[node.dataset.action];
      if (action) action(node, event);
      return;
    }
    // A record of time spent cannot be moved or selected, so the one thing a
    // press on it can mean is "show me".
    const session = event.target.closest('[data-session]');
    if (session) C.call('inspect', { id: session.dataset.task });
  });

  // A press on these is a choice made for the field that has the caret, not
  // a reason for the caret to leave it.
  document.addEventListener('mousedown', (event) => {
    if (event.target.closest('[data-keep-focus]')) event.preventDefault();
  });

  document.addEventListener('dblclick', (event) => {
    if (event.target.closest('button, input, textarea')) return;
    const row = event.target.closest('.row[data-id]');
    const block = event.target.closest('.entry[data-task]');
    const chip = event.target.closest('[data-allday-task]');
    const id = row ? row.dataset.id : (block ? block.dataset.task : (chip ? chip.dataset.alldayTask : null));
    if (id) C.call('inspect', { id });
  });

  document.addEventListener('contextmenu', (event) => {
    if (event.target.closest('input, textarea')) return;
    event.preventDefault();
    // Some browsers answer a long press with this, and a long press is how a
    // finger picks a task up.
    if (C.dragging) return;
    const sidebarItem = event.target.closest('.sb-item[data-menu]');
    if (sidebarItem) return C.sidebarMenu(sidebarItem, event);
    const entryRow = event.target.closest('.entry-row[data-entry]');
    if (entryRow) return C.entryMenu(entryRow, event);
    const block = event.target.closest('.entry.block');
    if (block) {
      C.selectBlock(block.dataset.block, block.dataset.task);
      return C.blockMenu(block, event);
    }
    const session = event.target.closest('[data-session]');
    if (session) return C.sessionMenu(session, event);
    const row = event.target.closest('.row[data-id]') || event.target.closest('[data-allday-task]');
    if (row) {
      const id = row.dataset.id || row.dataset.alldayTask;
      if (!C.ui.selection.includes(id)) C.select([id], id);
      return C.taskMenu(C.ui.selection.includes(id) ? C.ui.selection.slice() : [id], event);
    }
  });

  // ---- Text fields ---------------------------------------------------------

  document.addEventListener('input', (event) => {
    const role = event.target.dataset && event.target.dataset.role;
    if (role === 'composer') C.composerInput(event.target);
    else if (role && role.startsWith('detail')) C.detailInput(event.target);
  });

  document.addEventListener('focusout', (event) => {
    const role = event.target.dataset && event.target.dataset.role;
    if (!role) return;
    if (role === 'sb-edit') C.commitSidebarEdit(event.target, false);
    else if (role === 'detail-title' || role === 'detail-notes' || role === 'sub-title') C.detailCommit(event.target);
    else if (role === 'composer') { C.ui.completion = null; C.invalidate(); }
    else if (role === 'cal-add') C.calAddLeave(event.target);
  });

  function fieldKey(field, event) {
    const role = field.dataset.role;
    // A return that confirms a word being composed is the input method's, not ours.
    if (event.isComposing || event.keyCode === 229) return;
    if (role === 'composer') return C.composerKey(field, event);
    if (role === 'sb-edit') {
      if (event.key === 'Enter') field.blur();
      else if (event.key === 'Escape') { C.commitSidebarEdit(field, true); }
      return;
    }
    if (role === 'cal-add') {
      if (event.key === 'Enter') C.calAddFile(field);
      else if (event.key === 'Escape') { field.value = ''; field.blur(); }
      return;
    }
    if (role === 'section-add') {
      if (event.key === 'Enter') {
        const text = field.value.trim();
        if (!text) return;
        field.value = '';
        const args = { text };
        if (field.dataset.day) args.day = Number(field.dataset.day);
        C.call('createTask', args).catch(() => { field.value = text; });
      } else if (event.key === 'Escape') {
        field.blur();
      }
      return;
    }
    C.detailKey(field, event);
  }

  // ---- Keyboard ------------------------------------------------------------

  document.addEventListener('keydown', (event) => {
    const target = event.target;
    const typing = target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA');
    // From anywhere, a field included: it is how somebody gets from what they
    // are writing to something else. ⌘ alone on a Mac, where ⌃K and ⌃F are
    // what a text field edits itself with.
    if ((C.mac ? event.metaKey && !event.ctrlKey : event.ctrlKey) && !event.shiftKey && !event.altKey
      && ['k', 'f'].includes(event.key.toLowerCase()) && !C.dragging) {
      event.preventDefault();
      C.openPalette();
      return;
    }
    if (typing) return fieldKey(target, event);
    if (C.menuOpen() || C.dragging) return;

    const command = event.metaKey || event.ctrlKey;
    const selection = C.ui.selection;
    let handled = true;

    if (command && event.key.toLowerCase() === 'z') {
      C.call(event.shiftKey ? 'redo' : 'undo');
    } else if (command && event.key === 'Enter') {
      if (selection.length) C.call('setStatus', { ids: selection, status: 'done' }); else handled = false;
    } else if (command && event.key.toLowerCase() === 'i') {
      if (selection.length === 1) C.call('inspect', { id: selection[0] }); else handled = false;
    } else if (command && event.shiftKey && event.key.toLowerCase() === 's') {
      C.command('addSubtask');
    } else if (command && event.key.toLowerCase() === 'n') {
      C.focusComposer();
    } else if (command && event.key.toLowerCase() === 'a' && C.ui.focusArea !== 'calendar') {
      C.select(C.visibleRowIDs());
    } else if (command) {
      handled = false;
    } else if (event.key === 'Escape') {
      if (C.cardOpen()) C.actions['detail-close']();
      else if (selection.length) C.select([], null);
      else if (C.ui.selectedBlock) C.selectBlock(null);
      else handled = false;
    } else if (C.ui.focusArea === 'calendar' && C.ui.selectedBlock) {
      handled = blockKey(event);
    } else if (C.ui.focusArea === 'sidebar' && (event.key === 'ArrowDown' || event.key === 'ArrowUp')) {
      C.moveList(event.key === 'ArrowDown' ? 1 : -1);
    } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      C.moveSelection(event.key === 'ArrowDown' ? 1 : -1, event.shiftKey);
    } else if (event.key === 'Enter') {
      if (selection.length === 1) C.call('inspect', { id: selection[0] }); else handled = false;
    } else if (event.key === ' ') {
      if (selection.length) {
        const allDone = selection.every((id) => (C.findTask(id) || {}).done);
        C.call('setStatus', { ids: selection, status: allDone ? 'todo' : 'done' });
      } else handled = false;
    } else if (event.key === 'Backspace' || event.key === 'Delete') {
      if (selection.length) C.call('delete', { ids: selection.slice() }); else handled = false;
    } else {
      handled = false;
    }
    if (handled) event.preventDefault();
  });

  // A selected block answers the keyboard the way it answers the mouse:
  // arrows move it, shift-arrows change where it ends.
  function blockKey(event) {
    const entry = C.state.calendar.entries.find((item) => item.kind === 'block' && item.id === C.ui.selectedBlock);
    if (!entry) return false;
    const step = Math.max(5, C.state.prefs.snapMinutes || 15) * C.MIN;
    const set = (start, end, kind) => C.call('setBlockInterval', { id: entry.id, start, end, kind });
    const sameDay = (start, end) => C.startOfDay(start) === C.startOfDay(entry.start) && end - 1 < C.addDays(C.startOfDay(entry.start), 1) + 1;

    switch (event.key) {
      case 'Backspace':
      case 'Delete':
        C.call('deleteBlock', { id: entry.id });
        return true;
      case 'Enter':
        C.call('inspect', { id: entry.taskID });
        return true;
      case 'ArrowUp':
      case 'ArrowDown': {
        const delta = event.key === 'ArrowDown' ? step : -step;
        if (event.shiftKey) {
          if (entry.end + delta - entry.start >= step && sameDay(entry.start, entry.end + delta)) set(entry.start, entry.end + delta, 'resize');
        } else if (sameDay(entry.start + delta, entry.end + delta)) {
          set(entry.start + delta, entry.end + delta, 'move');
        }
        return true;
      }
      case 'ArrowLeft':
      case 'ArrowRight': {
        const days = event.key === 'ArrowRight' ? 1 : -1;
        const day = C.addDays(C.startOfDay(entry.start), days);
        const start = C.atMinutes(day, C.minutesInto(entry.start));
        set(start, start + (entry.end - entry.start), 'move');
        return true;
      }
      default:
        return false;
    }
  }

  // ---- Start ---------------------------------------------------------------

  if (!C.inApp) { C.listen(); C.offerHomeScreen(); }

  // A widget opens the task that was pressed.
  const wanted = new URLSearchParams(location.search).get('task');
  if (wanted) {
    history.replaceState(null, '', location.pathname);
    C.call('inspect', { id: wanted });
  }
})();
