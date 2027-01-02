// The task list: sections, rows, the composer under them.

(function () {
  const esc = C.esc;

  const priorityGlyph = { 1: '!', 2: '!!', 3: '!!!' };
  // The app names its section headings' icons the way the system does.
  const sectionIcons = {
    'exclamationmark.triangle': 'alert', star: 'star', sunrise: 'sunrise',
    calendar: 'calendar', 'calendar.badge.clock': 'upcoming', tray: 'tray',
  };

  // A row says nothing its heading, or the list's own name, has said already:
  // the project under a project, the tag under a tag, the day under a day.
  function meta(task, data, isChild) {
    const parts = [];
    // Shown away from what it is a part of.
    if (task.parent && !isChild) parts.push(`<span class="of">in ${esc(task.parent)}</span>`);
    const { selection: viewing, resolvedGrouping: grouping } = C.state.query;
    if (task.project && !isChild && grouping !== 'project' && viewing !== 'project.' + task.project.id) {
      parts.push(`<span style="--c:${esc(task.project.color)}"><i class="dot"></i>${esc(task.project.name)}</span>`);
    }
    const tags = task.tags.filter((tag) => viewing !== 'tag.' + tag.id && !(grouping === 'tag' && data.id === tag.id));
    for (const tag of tags.slice(0, 3)) {
      parts.push(`<span style="color:${esc(tag.color)}">#${esc(tag.name)}</span>`);
    }
    if (task.children.length) {
      const done = task.children.filter((child) => child.done).length;
      parts.push(`<span class="num">${done}/${task.children.length}</span>`);
    }
    if (task.estimate && !task.block) parts.push(`<span class="num">${C.duration(task.estimate)}</span>`);
    if (task.running) {
      parts.push(`<span class="timing num">${C.icon('timer', 12)}${C.duration(Math.max(1, task.tracked / 60))}</span>`);
    } else if (task.tracked > 0) {
      parts.push(`<span class="num">${C.icon('timer', 12)}${C.duration(Math.max(1, task.tracked / 60))}</span>`);
    }
    if (task.lastProgress) parts.push(`<span>${esc(task.lastProgress)}</span>`);
    return parts.join('');
  }

  function when(task, data) {
    if (task.quiet) return task.quiet;
    if (task.finished) return C.startOfDay(task.finished) === C.state.today ? 'Today' : C.weekday(task.finished);
    if (!task.due) return task.block ? C.time(task.block.start) : '';
    const day = C.startOfDay(task.dueAt);
    const today = day === C.startOfDay(Date.now());
    const known = data.date ? C.startOfDay(data.date) === day : today && C.state.query.selection === 'smart.today';
    const time = task.block && task.due.tone === 'neutral' ? C.time(task.block.start) : '';
    // An hour on its own is today's. On another day it needs to say which.
    if (known || (today && time)) return time;
    return task.due.text + (time ? ', ' + time : '');
  }

  function row(task, section, isChild) {
    const ui = C.ui;
    const selected = ui.selection.includes(task.id);
    const lifted = C.dragging && C.dragging.kind === 'task' && C.dragging.ids.includes(task.id);
    const target = C.dragTarget && C.dragTarget.kind === 'row' && C.dragTarget.id === task.id
      && C.dragTarget.section === section.id ? C.dragTarget : null;
    const color = task.project ? task.project.color : '';

    const at = when(task, section);
    const late = task.due && task.due.tone === 'late' && !task.done;
    const time = at ? `<span class="row-time${late ? ' late' : ''}">${esc(at)}</span>` : '';

    const details = meta(task, section, isChild);
    const classes = ['row'];
    if (isChild) classes.push('child');
    if (DECIDE.has(section.id)) classes.push('undecided');
    if (selected) classes.push('selected');
    if (task.done) classes.push('done');
    if (lifted) classes.push('lifted');
    if (target) classes.push(target.after ? 'drop-after' : 'drop-before');

    return `<div class="${classes.join(' ')}" data-key="t:${esc(task.id)}" data-id="${esc(task.id)}" `
      + `role="option" aria-selected="${selected}" aria-label="${esc(task.title + (task.done ? ', completed' : ''))}" `
      + `data-section="${esc(section.id)}"${section.date ? ` data-day="${section.date}"` : ''}`
      + `${isChild && task.parentID ? ` data-parent="${esc(task.parentID)}"` : ''}>`
      + `<button class="check${task.done ? ' on' : ''}" data-action="toggle-done" role="checkbox" aria-checked="${!!task.done}" `
      + `${color ? `style="--c:${esc(color)}"` : ''} title="${task.done ? 'Reopen' : 'Complete'}">${C.icon('check', 11)}</button>`
      + `<div class="row-body">`
      + `<div class="row-title">${esc(task.title) || '<span style="color:var(--text-3)">New task</span>'}</div>`
      + (details ? `<div class="row-meta">${details}</div>` : '')
      + (task.notesPreview && !DECIDE.has(section.id) ? `<div class="row-notes">${esc(task.notesPreview)}</div>` : '')
      + `</div>`
      + `<div class="row-trail">`
      // The buttons that only show under the pointer lie over the end of the
      // title, not beside it: space kept for them is space a title is cut
      // short for on every row nobody is pointing at.
      + `<span class="row-tools">`
      + (task.running || task.done ? '' : `<button class="icon-btn" data-action="toggle-timer" title="Start timing this task">${C.icon('play', 14)}</button>`)
      + `<button class="icon-btn" data-action="inspect" title="Show details (⌘I)">${C.icon('info', 14)}</button>`
      + `</span>`
      + (task.running ? `<button class="icon-btn running" data-action="toggle-timer" title="Stop the timer">${C.icon('stop', 14)}</button>` : '')
      + (task.priority ? `<span class="priority${task.priority === 3 ? ' high' : ''}">${priorityGlyph[task.priority]}</span>` : '')
      + (task.repeat ? `<span class="repeats" title="${esc(task.repeat)}">${C.icon('repeat', 12)}</span>` : '')
      + time
      + `</div>`
      + (DECIDE.has(section.id) ? decisions(task, section) : '')
      + `</div>`;
  }

  // ---- The weekly review ------------------------------------------------------

  // How much a day to come has been given, which is what says it is too full.
  function planned(data) {
    if (!C.state.review || !data.date) return '';
    const minutes = data.items.reduce((sum, task) => sum + (task.estimate || 0), 0);
    return minutes ? `<span class="count">${C.duration(minutes)} planned</span>` : '';
  }

  // What is under these wants an answer, and the answers are on the row: going
  // through ten of them by way of a menu is why nobody does it.
  const DECIDE = new Set(['review-past-due', 'review-stalled']);

  // The Monday to come. On a Monday that is a week away, today being a button
  // of its own.
  const monday = () => C.addDays(C.state.today, ((8 - new Date(C.state.today).getDay()) % 7) || 7);

  function decisions(task, data) {
    const choice = (to, label, title) => `<button class="text-btn" data-action="decide" data-to="${to}" title="${title}">${label}</button>`;
    return `<div class="decide">`
      + choice('today', 'Today', 'Do it today')
      + choice('monday', 'Monday', `Do it on ${esc(C.dayLabel(monday()))}`)
      + choice('day', 'Pick…', 'Any other day')
      + (data.id === 'review-stalled'
        ? choice('keep', 'Keep', 'Leave it as it is, and ask again in two weeks')
        : choice('none', 'No Date', 'Take the day off it'))
      // Finishing or cancelling one that repeats is how the next one comes.
      + (task.repeat ? choice('cancel', 'Skip', 'Skip this one. The next is filed') : choice('cancel', 'Cancel', 'Decide not to do it. It is kept, and can be found'))
      + `</div>`;
  }

  C.actions.decide = (node) => {
    const id = rowID(node);
    const ids = [id];
    const move = (day) => C.call('moveToDay', { ids, day });
    switch (node.dataset.to) {
      case 'today': return move(C.state.today);
      case 'monday': return move(monday());
      case 'none': return C.call('setWhen', { ids });
      case 'keep': return C.call('keep', { ids });
      case 'cancel': return C.call('setStatus', { ids, status: 'cancelled' });
      default:
        return C.openDatePicker({ rect: node.getBoundingClientRect() }, {
          day: null, allowTime: false, onChange: ({ day }) => { if (day != null) { C.closeMenu(); move(day); } },
        });
    }
  };

  C.actions['review-show'] = () => { C.ui.reviewOpen = !C.ui.reviewOpen; C.render(); };

  // More than these and what was done is a wall between somebody and what is
  // to be decided, so the numbers stand for it until it is asked for.
  const DONE_SHOWN = 6;

  function finished(data) {
    const { minutes, projects } = C.state.review;
    const count = data.items.length;
    const folds = count > DONE_SHOWN;
    const open = !folds || C.ui.reviewOpen;
    const amount = (item) => [item.done || '', item.minutes ? C.duration(item.minutes) : ''].filter(Boolean).join(' · ');
    return `<div class="section" data-key="s:review-done">`
      + `<div class="section-head"><span>${esc(data.title)}</span><span class="count">${count}</span>`
      + (minutes ? `<span class="count">${C.duration(minutes)} recorded</span>` : '')
      + (folds ? `<span class="spacer"></span><button class="text-btn" data-action="review-show">${open ? 'Hide' : 'Show All'}</button>` : '')
      + `</div>`
      // One project with its tasks under it has said so on each of them.
      + (projects.length > 1 || !open ? `<div class="tally">${projects.map((item) => (
        `<span>${item.color ? `<i class="dot" style="--c:${esc(item.color)}"></i>` : ''}${esc(item.name)}<em>${amount(item)}</em></span>`)).join('')}</div>` : '')
      + (!count ? `<div class="hint review-none">Nothing ticked off this week.</div>` : '')
      + (open ? data.items.map((task) => row(task, data, false)).join('') : '')
      + `</div>`
      + (C.state.sections.some((other) => DECIDE.has(other.id)) ? ''
        : `<div class="section" data-key="s:review-clear"><div class="hint review-none">Nothing is late, and nothing has been left lying.</div></div>`);
  }

  function section(data) {
    if (data.id === 'review-done') return finished(data);
    const dropDay = C.dragTarget && C.dragTarget.kind === 'section' && C.dragTarget.id === data.id;
    let html = `<div class="section" data-key="s:${esc(data.id)}">`;
    // Work filed nowhere leads the list and needs no name for it.
    if (data.title && data.id !== 'no-project') {
      html += `<div class="section-head${dropDay ? ' drop' : ''}" data-section-head="${esc(data.id)}"`
        + `${data.date ? ` data-day="${data.date}"` : ''}${data.color ? ` style="--c:${esc(data.color)}"` : ''}>`
        + `${!data.color && sectionIcons[data.symbol] ? C.icon(sectionIcons[data.symbol], 12) : ''}`
        + `<span>${esc(data.title)}</span>${data.items.length ? `<span class="count">${data.items.length}</span>` : ''}${planned(data)}</div>`;
    }
    for (const task of data.items) {
      html += row(task, data, false);
      if (DECIDE.has(data.id)) continue;
      for (const child of task.children) html += row(child, data, true);
    }
    if (data.quickAdd) {
      html += `<div class="row add" data-key="add">`
        + `<span class="plus">${C.icon('plus', 13)}</span>`
        + `<input type="text" data-role="section-add" ${data.date ? `data-day="${data.date}"` : ''} placeholder="Add task" spellcheck="false">`
        + `</div>`;
    }
    return html + `</div>`;
  }

  function stateLabel(query) {
    const parts = [];
    const grouping = query.groupings.find((entry) => entry.id === query.resolvedGrouping);
    const sort = query.sorts.find((entry) => entry.id === query.sort);
    if (query.resolvedGrouping !== 'none' && grouping) parts.push('By ' + grouping.title.toLowerCase());
    if (query.sort !== 'manual' && sort) parts.push('sorted by ' + sort.title.toLowerCase());
    if (query.showsCompleted) parts.push('with completed');
    if (query.canHoldOverdue && !C.state.prefs.showsOverdue) parts.push('without overdue');
    return parts.join(', ');
  }

  C.renderList = function (isFirst, isLast) {
    const { query, sections } = C.state;
    const ui = C.ui;
    const review = C.state.review;
    const empty = query.isEmpty && !review;
    const chips = query.chips.concat(ui.composerChips || []);
    const completion = ui.completion;

    return `<section class="pane list${isFirst ? ' first' : ''}${C.dragTarget && C.dragTarget.kind === 'unschedule' ? ' drop-unschedule' : ''}" data-key="list">`
      + `<div class="pane-inner">`
      + `<header class="pane-head" data-chrome>`
      + (!C.sidebarDocked() ? `<button class="icon-btn" data-action="toggle-sidebar" title="Show sidebar (⌃⌘S)">${C.icon('sidebar')}</button>` : '')
      + `<button class="list-title" data-action="list-menu" style="--c:${esc(query.tint)}">${esc(query.title)}${C.icon('chevronDown', 13)}</button>`
      + `<span class="list-state">${review ? '' : esc(stateLabel(query))}</span>`
      + `<span class="spacer"></span>`
      // The review is its own arrangement, and has no other.
      + (review ? '' : `<button class="icon-btn" data-action="sort-menu" title="Group, sort, and show completed">${C.icon('sort')}</button>`)
      + (isLast ? C.layoutSwitch() : '')
      + `</header>`
      + `<div class="list-scroll" data-key="scroll" role="listbox" aria-multiselectable="true" aria-label="${esc(query.title)}">`
      + (empty
        ? `<div class="empty">${C.icon('done', 30)}<b>Nothing here</b><span>${C.remote || C.phone() ? 'Add a task below.' : 'Add a task below, or press ⌥Space anywhere.'}</span></div>`
        : sections.map(section).join(''))
      + `</div>`
      + `<footer class="composer" data-key="composer">`
      + (completion && (completion.matches.length || completion.creates)
        // Keyed, all three: the suggestions come and go above the field, and
        // matched by position the field would be taken for them and rebuilt —
        // losing the caret and everything typed so far.
        ? `<div class="completion" data-key="completion" data-keep-focus>${completion.matches.map((match, index) => (
          `<div class="${index === completion.index ? 'on' : ''}" data-action="pick-completion" data-index="${index}" style="--c:${esc(match.color)}">`
          + `<i class="dot"></i>${esc(completion.sigil + match.name)}</div>`)).join('')}`
          // Not a choice, only a notice: a tag nobody has used yet is made by
          // being typed, and it is better to know that before pressing return
          // on a misspelling.
          + (completion.creates ? `<div class="creates">${C.icon('plus', 11)}Create #${esc(completion.creates)}</div>` : '')
          + `</div>`
        : '')
      + `<div class="composer-field" data-key="field">${C.icon('plus', 15)}`
      + `<input type="text" data-role="composer" placeholder="${C.phone() ? 'New task — #tag  @project  tomorrow 2pm' : 'New task — try  #tag  @project  !2  ~45m  tomorrow 2pm'}" spellcheck="false"></div>`
      + `<div class="chips" data-key="chips">${chips.map((chip) => `<span class="chip">${esc(chip)}</span>`).join('')}</div>`
      + `</footer>`
      + `<div class="unschedule-hint"><span>Drop to take it off the calendar</span></div>`
      + `</div>`
      + `</section>`;
  };

  // ---- Selection -----------------------------------------------------------

  C.visibleRowIDs = function () {
    return Array.from(document.querySelectorAll('.list-scroll .row[data-id]')).map((node) => node.dataset.id);
  };

  let selecting = 0;
  C.selecting = () => selecting > 0;

  C.select = function (ids, anchor) {
    const same = ids.length === C.ui.selection.length && ids.every((id) => C.ui.selection.includes(id));
    C.ui.selection = ids.slice();
    // A selection made any other way starts over from its own end.
    if (anchor !== undefined) { C.ui.anchor = anchor; C.ui.lead = anchor; }
    if (same) return;
    C.invalidate();
    selecting += 1;
    C.askedSelection = { ids: ids.slice(), until: Date.now() + 1000 };
    C.call('select', { ids }).catch(() => {}).finally(() => { selecting -= 1; });
  };

  // What a press on a row does to the selection. Returns true when collapsing
  // to this one row has to wait for the release, because the press may turn
  // out to be the start of dragging the whole selection.
  C.pressRow = function (id, event) {
    const current = C.ui.selection;
    if (event.metaKey) {
      C.select(current.includes(id) ? current.filter((other) => other !== id) : current.concat(id), id);
      return false;
    }
    if (event.shiftKey && C.ui.anchor) {
      const order = C.visibleRowIDs();
      const from = order.indexOf(C.ui.anchor);
      const to = order.indexOf(id);
      if (from >= 0 && to >= 0) {
        C.select(order.slice(Math.min(from, to), Math.max(from, to) + 1));
        return false;
      }
    }
    if (current.includes(id) && current.length > 1) return true;
    C.select([id], id);
    return false;
  };

  // ↑ and ↓ move one row; with shift they move the far end of a range that
  // stays pinned at the row it started from — so going back the other way
  // lets rows go again instead of only ever taking more.
  C.moveSelection = function (delta, extend) {
    const order = C.visibleRowIDs();
    if (!order.length) return;
    const current = C.ui.selection;
    const lead = order.indexOf(C.ui.lead || current[current.length - 1]);
    const next = C.clamp(lead < 0 ? (delta > 0 ? 0 : order.length - 1) : lead + delta, 0, order.length - 1);
    const id = order[next];
    const anchor = order.indexOf(C.ui.anchor);
    if (extend && current.length && anchor >= 0) {
      C.select(order.slice(Math.min(anchor, next), Math.max(anchor, next) + 1));
      C.ui.lead = id;
    } else {
      C.select([id], id);
    }
    const node = document.querySelector(`.list-scroll .row[data-id="${CSS.escape(id)}"]`);
    if (node) node.scrollIntoView({ block: 'nearest' });
  };

  // ---- Actions -------------------------------------------------------------

  const rowID = (node) => node.closest('[data-id]').dataset.id;

  C.actions['toggle-done'] = (node) => C.call('toggleDone', { id: rowID(node) });
  C.actions['toggle-timer'] = (node) => C.call('toggleTimer', { id: rowID(node) });
  C.actions['inspect'] = (node) => { C.select([rowID(node)], rowID(node)); C.call('inspect', { id: rowID(node) }); };

  C.actions['list-menu'] = (node) => {
    const { sidebar, query } = C.state;
    const pick = (key) => () => C.call('setSelection', { key });
    const items = sidebar.smart.map((list) => ({
      label: list.title, icon: C.smartIcons[list.id] || 'list', checked: list.key === query.selection || undefined, action: pick(list.key),
    }));
    if (sidebar.projects.length) {
      items.push({ separator: true }, { heading: 'Projects' });
      for (const project of sidebar.projects) {
        items.push({ label: project.name, color: project.color, checked: project.key === query.selection || undefined, action: pick(project.key) });
      }
    }
    // Every tag, the empty ones too: this is the way to a tag's list with
    // the sidebar shut, and a tag with nothing in it yet still has a list.
    const tags = sidebar.tags;
    if (tags.length) {
      items.push({ separator: true }, { heading: 'Tags' });
      for (const tag of tags) {
        items.push({ label: '#' + tag.name, color: tag.color, checked: tag.key === query.selection || undefined, action: pick(tag.key) });
      }
    }
    C.openMenu({ rect: node.getBoundingClientRect() }, items);
  };

  C.actions['sort-menu'] = (node) => {
    const query = C.state.query;
    const items = [{ heading: 'Group by' }];
    for (const grouping of query.groupings) {
      items.push({ label: grouping.title, checked: grouping.id === query.grouping, action: () => C.call('setGrouping', { value: grouping.id }) });
    }
    items.push({ separator: true }, { heading: 'Sort by' });
    for (const sort of query.sorts) {
      items.push({ label: sort.title, checked: sort.id === query.sort, action: () => C.call('setSort', { value: sort.id }) });
    }
    items.push({ separator: true });
    items.push({ label: 'Show Completed', checked: query.showsCompleted, action: () => C.call('setShowsCompleted', { value: !query.showsCompleted }) });
    if (query.canHoldOverdue) {
      const shows = C.state.prefs.showsOverdue;
      items.push({ label: 'Show Overdue', checked: shows, action: () => C.call('setShowsOverdue', { value: !shows }) });
    }
    items.push({ separator: true }, {
      note: `Remembered for ${query.title}.` + (query.canHoldOverdue ? ' Overdue applies to Today, Upcoming and the menu bar.' : ''),
    });
    C.openMenu({ rect: node.getBoundingClientRect(), align: 'end' }, items);
  };

  C.taskMenu = function (ids, event) {
    const first = C.findTask(ids[0]);
    const one = ids.length === 1;
    const allDone = ids.every((id) => (C.findTask(id) || {}).done);
    const { projects } = C.state.sidebar;
    C.openMenu({ x: event.clientX, y: event.clientY }, [
      one ? { label: 'Show Details', hint: '⌘I', action: () => C.call('inspect', { id: ids[0] }) } : null,
      {
        label: allDone ? 'Reopen' : 'Complete',
        hint: allDone ? '' : '⌘↩',
        action: () => C.call('setStatus', { ids, status: allDone ? 'todo' : 'done' }),
      },
      one ? { label: first && first.running ? 'Stop Timer' : 'Start Timer', action: () => C.call('toggleTimer', { id: ids[0] }) } : null,
      { separator: true },
      {
        label: 'Priority',
        children: [['None', 0], ['Low', 1], ['Medium', 2], ['High', 3]].map(([label, priority]) => ({
          label, checked: one && first ? first.priority === priority : undefined,
          action: () => C.call('setPriority', { ids, priority }),
        })),
      },
      {
        label: 'Move to Project',
        children: [{ label: 'No Project', action: () => C.call('setProject', { ids }) }]
          .concat(projects.length ? [{ separator: true }] : [])
          .concat(projects.map((project) => ({
            label: project.name, color: project.color,
            action: () => C.call('setProject', { ids, project: project.id }),
          }))),
      },
      {
        label: 'When',
        children: [
          { label: 'Today', action: () => C.call('moveToDay', { ids, day: C.state.today }) },
          { label: 'Tomorrow', action: () => C.call('moveToDay', { ids, day: C.addDays(C.state.today, 1) }) },
          { label: 'Next Week', action: () => C.call('moveToDay', { ids, day: C.addDays(C.state.today, 7) }) },
          { separator: true },
          { label: 'No Date', action: () => C.call('setWhen', { ids }) },
        ],
      },
      one ? { label: first && first.parentID ? 'Add Another Subtask' : 'Add Subtask', hint: '⇧⌘S', action: () => C.addSubtask(ids[0]) } : null,
      { separator: true },
      { label: one ? 'Delete' : `Delete ${ids.length} Tasks`, danger: true, hint: '⌫', action: () => C.call('delete', { ids }) },
    ]);
  };

  // Opens the task and puts the caret on a new line under its subtasks. Asked
  // of a subtask, that is its parent: subtasks do not have subtasks here, and
  // "another one beside this" is what somebody standing on one means.
  C.addSubtask = async function (id) {
    const task = C.findTask(id);
    const owner = task && task.parentID ? task.parentID : id;
    await C.call('inspect', { id: owner });
    let tries = 0;
    const look = () => {
      const panel = document.querySelector('.detail');
      const field = panel && panel.dataset.id === owner ? panel.querySelector('[data-role="sub-add"]') : null;
      if (field) { field.focus(); field.scrollIntoView({ block: 'nearest' }); return; }
      if (++tries < 30) setTimeout(look, 30);
    };
    look();
  };

  // What the menu bar asks for by name. The page decides what it means,
  // because only the page knows what is selected, focused and open.
  C.command = function (name) {
    const selection = C.ui.selection;
    if (name === 'addSubtask') {
      const id = selection.length === 1 ? selection[0] : (C.state.detail && C.state.detail.id);
      if (id) C.addSubtask(id);
    } else if (name === 'search') {
      C.openPalette();
    } else if (name === 'goToDate') {
      C.showDate();
    }
  };

  // ---- Composer ------------------------------------------------------------

  C.focusComposer = function () {
    if (C.ui.layout === 'calendar') {
      C.ui.layout = 'split';
      C.keepArrangement('setLayout', { value: 'split' });
      C.render();
    }
    const field = document.querySelector('[data-role="composer"]');
    if (field) field.focus();
  };

  // The `@project` or `#tag` being typed at the end of the field, if any.
  function completionFor(text) {
    const match = /(?:^|\s)([@#])([^\s@#]*)$/.exec(text);
    if (!match) return null;
    const sigil = match[1];
    const typed = match[2].toLowerCase();
    const source = sigil === '@' ? C.state.sidebar.projects : C.state.sidebar.tags;
    const starts = source.filter((entry) => entry.name.toLowerCase().startsWith(typed));
    const contains = source.filter((entry) => !entry.name.toLowerCase().startsWith(typed) && entry.name.toLowerCase().includes(typed));
    const matches = starts.concat(contains).slice(0, 6)
      .filter((entry) => entry.name.toLowerCase() !== typed);
    // A tag is made by being typed; a project is not, so there is nothing to
    // announce for one.
    const exists = source.some((entry) => entry.name.toLowerCase() === typed);
    const creates = sigil === '#' && typed && !exists ? match[2] : '';
    if (!matches.length && !creates) return null;
    return { sigil, start: text.length - match[2].length - 1, matches, index: 0, creates };
  }

  let parseTimer = null;
  C.composerInput = function (field) {
    C.ui.completion = completionFor(field.value);
    C.invalidate();
    clearTimeout(parseTimer);
    parseTimer = setTimeout(async () => {
      const text = field.value;
      if (!text.trim()) { C.ui.composerChips = []; return C.invalidate(); }
      try {
        const parsed = await C.call('parseCapture', { text });
        if (field.value === text) { C.ui.composerChips = parsed.chips; C.invalidate(); }
      } catch (_) { /* said already */ }
    }, 90);
  };

  function acceptCompletion(field, index) {
    const completion = C.ui.completion;
    if (!completion) return;
    const match = completion.matches[index];
    if (!match) return;
    field.value = field.value.slice(0, completion.start) + completion.sigil + match.name.replace(/\s+/g, '-') + ' ';
    C.composerInput(field);
    field.focus();
  }

  C.actions['pick-completion'] = (node) => {
    acceptCompletion(document.querySelector('[data-role="composer"]'), Number(node.dataset.index));
  };

  C.composerKey = function (field, event) {
    const completion = C.ui.completion;
    if (completion && completion.matches.length) {
      const count = completion.matches.length;
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
        completion.index = (completion.index + (event.key === 'ArrowDown' ? 1 : count - 1)) % count;
        C.invalidate();
        return event.preventDefault();
      }
      if (event.key === 'Tab' || event.key === 'Enter') {
        acceptCompletion(field, completion.index);
        return event.preventDefault();
      }
      if (event.key === 'Escape') {
        C.ui.completion = null;
        C.invalidate();
        return event.preventDefault();
      }
    }
    if (event.key === 'Enter') {
      const text = field.value.trim();
      if (!text) return;
      field.value = '';
      C.ui.composerChips = [];
      C.ui.completion = null;
      C.call('createTask', { text }).then((created) => {
        if (created && created.id) C.revealTask(created.id);
      }).catch(() => { field.value = text; });
      C.invalidate();
    } else if (event.key === 'Escape') {
      field.blur();
    }
  };

  // Scrolls a task into view once the state that contains it has arrived.
  C.revealTask = function (id) {
    let tries = 0;
    const look = () => {
      const node = document.querySelector(`.list-scroll .row[data-id="${CSS.escape(id)}"]`);
      if (node) return node.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
      if (++tries < 20) setTimeout(look, 50);
    };
    look();
  };
})();
