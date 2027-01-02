// A task's detail. Where it is drawn is card.js's business.
//
// The title and the notes are the page; everything else is a row of small
// buttons that say their current value and open a menu to change it. A task's
// time is said once, on the "when" button, rather than in three places.

(function () {
  const esc = C.esc;
  const priorities = ['None', 'Low', 'Medium', 'High'];
  // The four a task can be put in by hand. "Doing" is the one the checkbox
  // cannot say, and it matters: a task being done is in Today whatever its date.
  const statuses = [
    { id: 'todo', title: 'To Do', icon: 'todo' },
    { id: 'doing', title: 'Doing', icon: 'doing' },
    { id: 'done', title: 'Done', icon: 'done' },
    { id: 'cancelled', title: 'Cancelled', icon: 'cancelled' },
  ];
  const statusOf = (task) => statuses.find((status) => status.id === task.status) || { id: task.status, title: 'To Do', icon: 'todo' };

  function whenLabel(task) {
    if (task.block) {
      const day = C.startOfDay(task.block.start);
      const name = day === C.state.today ? 'Today' : (day === C.addDays(C.state.today, 1) ? 'Tomorrow' : C.dayLabel(day));
      return `${name}, ${C.timeRange(task.block.start, task.block.end)}`;
    }
    if (task.dueAt) {
      const day = C.startOfDay(task.dueAt);
      if (day === C.state.today) return 'Today';
      if (day === C.addDays(C.state.today, 1)) return 'Tomorrow';
      return C.dayLabel(day);
    }
    return 'When';
  }

  // One entry: the day, the stretch of time it covers, how long that was, and
  // what was written about it. Pressing it opens it for correction — a
  // mistimed entry is the common reason to be looking at this list at all.
  function entryRow(entry) {
    const today = C.startOfDay(entry.start) === C.state.today;
    const day = today ? 'Today' : new Date(entry.start).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
    const session = entry.kind === 'session';
    const range = !session ? C.time(entry.start)
      : (entry.running ? `${C.time(entry.start)} – now` : C.timeRange(entry.start, entry.end || entry.start));
    return `<div class="entry-row${entry.running ? ' running' : ''}" data-key="p:${esc(entry.id)}" data-entry="${esc(entry.id)}" data-action="edit-entry">`
      + `<span class="glyph">${C.icon(session ? 'timer' : 'note', 11)}</span>`
      + `<div class="entry-main"><div class="entry-line"><b>${esc(day)}</b><span class="range">${esc(range)}</span>`
      + (session ? `<span class="len">${C.duration(Math.max(1, entry.seconds / 60))}</span>` : '')
      + `</div>${entry.note ? `<div class="what">${esc(entry.note)}</div>` : ''}</div>`
      + `</div>`;
  }

  C.renderDetail = function () {
    const event = C.renderEvent();
    if (event) return event;
    const task = C.state.detail;
    if (!task) return `<aside class="detail" data-key="detail"></aside>`;

    const late = task.due && task.due.tone === 'late' && !task.done && !task.block;
    const scheduled = !!task.block;
    const done = task.children.filter((child) => child.done).length;
    const ui = C.ui;
    const trackedMinutes = Math.floor(task.tracked / 60);

    const status = statusOf(task);
    const running = task.entries.find((entry) => entry.running);
    const previewing = ui.notesPreview === task.id && !!task.notes.trim();

    const props = [
      `<button class="prop status-${esc(status.id)}${status.id === 'todo' ? '' : ' set'}" data-action="prop-status" title="Status">`
        + `${C.icon(status.icon, 14)}<span>${esc(status.title)}</span></button>`,
      `<button class="prop${task.dueAt || scheduled ? ' set' : ''}${late ? ' late' : ''}" data-action="prop-when">`
        + `${C.icon(scheduled ? 'clock' : 'calendar', 14)}<span>${esc(whenLabel(task))}</span></button>`,
      `<button class="prop${task.estimate ? ' set' : ''}" data-action="prop-estimate" title="${scheduled ? 'How long the block is' : 'How long you think it will take'}">`
        + `${C.icon('timer', 14)}<span>${task.estimate ? C.duration(task.estimate) : 'Estimate'}</span></button>`,
      `<button class="prop${task.project ? ' set' : ''}" data-action="prop-project" ${task.project ? `style="--c:${esc(task.project.color)}"` : ''}>`
        + (task.project ? `<i class="dot"></i><span>${esc(task.project.name)}</span>` : `${C.icon('folder', 14)}<span>Project</span>`)
        + `</button>`,
      `<button class="prop${task.priority ? ' set' : ''}" data-action="prop-priority">`
        + `${C.icon('flag', 14)}<span>${task.priority ? priorities[task.priority] : 'Priority'}</span></button>`,
    ];
    if (!task.parentID) {
      props.splice(2, 0, `<button class="prop${task.repeat ? ' set' : ''}" data-action="prop-repeat" title="Finishing it files the next one">`
        + `${C.icon('repeat', 14)}<span>${esc(task.repeat || 'Repeat')}</span></button>`);
    }
    for (const tag of task.tags) {
      props.push(`<button class="prop tagged" data-action="prop-tags" style="--c:${esc(tag.color)}"><span>#${esc(tag.name)}</span></button>`);
    }
    props.push(`<button class="prop" data-action="prop-tags">${C.icon('tag', 14)}<span>${task.tags.length ? 'Tags' : 'Tag'}</span></button>`);
    // Out of every list until that day — so it is said here, where somebody
    // wondering why the task went missing will be looking.
    if (task.deferAt) {
      props.push(`<button class="prop set" data-action="prop-defer" title="Hidden from Today and Anytime until then">`
        + `${C.icon('pause', 14)}<span>Deferred until ${esc(C.dayLabel(task.deferAt))}</span></button>`);
    }

    const subtasks = task.children.map((child) => (
      `<div class="sub${child.done ? ' done' : ''}" data-key="c:${esc(child.id)}" data-id="${esc(child.id)}">`
      + `<button class="check small${child.done ? ' on' : ''}" data-action="toggle-done">${C.icon('check', 9)}</button>`
      + `<input type="text" data-role="sub-title" value="${esc(child.title)}" placeholder="Subtask" spellcheck="false">`
      + `<button class="icon-btn" data-action="delete-sub" title="Delete subtask">${C.icon('close', 12)}</button>`
      + `</div>`)).join('');

    return `<aside class="detail${task.done ? ' done' : ''}" data-key="detail" data-id="${esc(task.id)}" role="dialog" aria-label="${esc(task.title)}">`
      + `<i class="arrow"></i>`
      + `<div class="detail-head">`
      + `<button class="icon-btn" data-action="detail-more" title="More">${C.icon('more')}</button>`
      + `<button class="icon-btn" data-action="detail-close" title="Close (Esc)">${C.icon('close')}</button>`
      + `</div>`
      + `<div class="detail-scroll" data-key="body:${esc(task.id)}">`
      + `<div class="detail-title-row">`
      + `<button class="check${task.done ? ' on' : ''}" data-action="toggle-done" ${task.project ? `style="--c:${esc(task.project.color)}"` : ''}>${C.icon('check', 11)}</button>`
      + `<textarea class="detail-title" data-role="detail-title" rows="1" placeholder="Title" spellcheck="false">${esc(task.title)}</textarea>`
      + `</div>`
      + `<div class="props">${props.join('')}</div>`
      + (task.calibration ? `<div class="hint" title="${esc(task.calibrationBasis || '')}">${esc(task.calibration)}</div>` : '')
      + `<div class="block-title">NOTES<span class="spacer"></span>`
      + (task.notes.trim() ? `<button class="text-btn" data-action="notes-preview" title="${previewing ? 'Back to editing' : 'Read it with its formatting and links'}">${previewing ? 'Edit' : 'Preview'}</button>` : '')
      + `</div>`
      + (previewing
        ? `<div class="detail-notes rendered" data-key="notes-read">${C.inlineMarkdown(task.notes)}</div>`
        : `<textarea class="detail-notes" data-key="notes-edit" data-role="detail-notes" placeholder="Add notes">${esc(task.notes)}</textarea>`)

      + (task.parentID ? '' : `<div class="block-title">SUBTASKS${task.children.length ? `<span class="count">${done}/${task.children.length}</span>` : ''}</div>`
        + subtasks
        + `<div class="sub add" data-key="add"><span class="plus">${C.icon('plus', 12)}</span>`
        + `<input type="text" data-role="sub-add" placeholder="Add subtask" spellcheck="false"></div>`)

      + `<div class="block-title">TIME</div>`
      + `<div class="timer-row">`
      + `<button class="pill-btn${task.running ? ' on' : ''}" data-action="toggle-timer">`
      + `${C.icon(task.running ? 'stop' : 'play', 13)}`
      + `${task.running ? `Stop${running ? ` ${C.duration(Math.max(1, Math.floor(running.seconds / 60)))}` : ''}` : 'Start Timer'}</button>`
      + `<button class="text-btn" data-action="log-time" title="Record time you already spent, on any day">Log Time…</button>`
      + `<span class="spacer"></span>`
      + (trackedMinutes > 0 || task.running
        ? `<span class="timer-total">${C.duration(Math.max(1, trackedMinutes))}`
          + `${task.estimate ? ` of ${C.duration(task.estimate)}` : ' tracked'}</span>`
        : '')
      + `</div>`
      + `<div class="log-field">${C.icon('note', 13)}`
      + `<input type="text" data-role="log" placeholder="${task.running ? 'What did you get done? Saved when you stop' : 'Note where the work got to'}" spellcheck="false"></div>`
      + (task.entries.length ? task.entries.map(entryRow).join('') : `<div class="hint nothing">Nothing recorded yet.</div>`)
      + `</div>`
      + `</aside>`;
  };

  // Text areas grow with what is in them instead of scrolling inside the card.
  // They are nothing for a moment on the way, and the card's own scroll would
  // give up its place to that.
  C.fitTextAreas = function () {
    const scroll = document.querySelector('.detail-scroll');
    const top = scroll ? scroll.scrollTop : 0;
    for (const area of document.querySelectorAll('.detail textarea')) {
      area.style.height = 'auto';
      area.style.height = area.scrollHeight + 'px';
    }
    if (scroll && scroll.scrollTop !== top) scroll.scrollTop = top;
  };

  // ---- Edits ---------------------------------------------------------------

  const id = () => C.state.detail && C.state.detail.id;

  let notesTimer = null;
  let notesPending = null;
  C.flushNotes = function () {
    clearTimeout(notesTimer);
    if (!notesPending) return;
    const { task, notes } = notesPending;
    notesPending = null;
    C.call('setNotes', { id: task, notes }).catch(() => {});
  };

  C.detailInput = function (field) {
    const role = field.dataset.role;
    if (role === 'detail-notes') {
      // Typing saves itself, a moment after it stops — and at once when the
      // panel moves on to another task, so nothing typed is left behind.
      notesPending = { task: id(), notes: field.value };
      clearTimeout(notesTimer);
      notesTimer = setTimeout(C.flushNotes, 500);
    }
    if (role === 'detail-title' || role === 'detail-notes') { C.fitTextAreas(); C.placeCard(); }
  };

  C.detailCommit = function (field) {
    const role = field.dataset.role;
    if (role === 'detail-title') {
      const task = field.closest('.detail').dataset.id;
      const title = field.value.replace(/\s*\n+\s*/g, ' ').trim();
      if (title) C.call('rename', { id: task, title }).catch(() => {});
      else field.value = (C.state.detail || {}).title || '';
    } else if (role === 'detail-notes') {
      C.flushNotes();
    } else if (role === 'sub-title') {
      const title = field.value.trim();
      const child = field.closest('[data-id]').dataset.id;
      if (title) C.call('rename', { id: child, title }).catch(() => {});
    }
  };

  C.detailKey = function (field, event) {
    const role = field.dataset.role;
    if (event.isComposing) return;
    if (role === 'detail-title' && event.key === 'Enter') {
      event.preventDefault();
      field.blur();
    } else if (role === 'sub-add' && event.key === 'Enter') {
      const title = field.value.trim();
      if (!title) return;
      field.value = '';
      C.call('addSubtask', { id: id(), title }).catch(() => { field.value = title; });
    } else if (role === 'sub-title' && event.key === 'Enter') {
      field.blur();
    } else if (role === 'log' && event.key === 'Enter') {
      const text = field.value.trim();
      if (!text) return;
      field.value = '';
      const task = C.state.detail;
      (task.running ? C.call('stopTimer', { id: task.id, note: text }) : C.call('logProgress', { id: task.id, text }))
        .catch(() => { field.value = text; });
    } else if (event.key === 'Escape') {
      // Leaving a field keeps what was typed in it. From the title or the
      // notes that is also the way out of the panel: one key, not one to
      // put the caret down and another to close.
      field.blur();
      event.stopPropagation();
      if (role === 'detail-title' || role === 'detail-notes') C.actions['detail-close']();
    }
  };

  // ---- Actions -------------------------------------------------------------

  C.actions['detail-close'] = () => {
    C.flushNotes();
    if (C.ui.event) { C.ui.event = null; C.invalidate(); }
    C.call('inspect', {});
  };
  C.actions['delete-sub'] = (node) => C.call('delete', { ids: [node.closest('[data-id]').dataset.id] });
  // ---- The time entry editor ------------------------------------------------

  const timeValue = (ms) => {
    const d = new Date(ms);
    return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  };
  // A day from a date field and a time from a time field, as one moment.
  const moment = (day, time) => {
    const [y, m, d] = day.split('-').map(Number);
    const [h, min] = time.split(':').map(Number);
    return new Date(y, m - 1, d, h || 0, min || 0, 0, 0).getTime();
  };

  // `entry` is the one being corrected, or null to record something new.
  C.openEntryEditor = function (at, entry) {
    const task = C.state.detail;
    if (!task) return;
    const now = Date.now();
    const start = entry ? entry.start : now - 30 * C.MIN;
    const end = entry && entry.end ? entry.end : Math.max(start, now);
    const running = !!(entry && entry.running);
    let kind = entry ? entry.kind : 'session';

    C.openPopover(at, (node, close) => {
      node.classList.add('entry-editor');
      node.innerHTML = `<div class="form-title">${entry ? 'Edit Entry' : 'Log Time'}</div>`
        + (entry ? '' : `<div class="segmented kinds"><button type="button" data-kind="session">Time spent</button>`
          + `<button type="button" data-kind="note">Just a note</button></div>`)
        + `<label><span>Day</span><input type="date" name="day" value="${C.dateInputValue(start)}"></label>`
        + `<label><span class="from-label">From</span><input type="time" name="from" value="${timeValue(start)}" autofocus></label>`
        + `<label class="to-row"><span>To</span><input type="time" name="to" value="${timeValue(end)}"><em class="length"></em></label>`
        + `<div class="form-note running-note">Still running — stop the timer to set an end.</div>`
        + `<label><span>Note</span><input type="text" name="note" placeholder="What got done" value="${esc(entry ? entry.note : '')}" spellcheck="false"></label>`
        + `<div class="form-buttons">`
        + (entry && !running ? `<button type="button" class="text-btn danger" data-do="delete">Delete</button>` : '')
        + `<span class="spacer"></span>`
        + `<button type="button" class="text-btn" data-do="cancel">Cancel</button>`
        + `<button type="button" class="pill-btn on" data-do="save">${entry ? 'Save' : 'Add'}</button>`
        + `</div>`;

      const field = (name) => node.querySelector(`[name="${name}"]`);
      const values = () => {
        const from = moment(field('day').value, field('from').value);
        let to = moment(field('day').value, field('to').value);
        // An end before the start is the small hours of the next day.
        if (to <= from) to += 24 * 60 * C.MIN;
        return { from, to, minutes: Math.round((to - from) / C.MIN), note: field('note').value.trim() };
      };
      const valid = () => {
        if (!field('day').value || !field('from').value) return false;
        if (kind === 'note') return !!field('note').value.trim() || !!entry;
        return running || (!!field('to').value && field('from').value !== field('to').value);
      };

      function refresh() {
        const session = kind === 'session';
        for (const button of node.querySelectorAll('[data-kind]')) button.classList.toggle('on', button.dataset.kind === kind);
        node.querySelector('.from-label').textContent = session ? 'From' : 'At';
        node.querySelector('.to-row').style.display = session && !running ? '' : 'none';
        node.querySelector('.running-note').style.display = running ? '' : 'none';
        const same = field('from').value === field('to').value;
        node.querySelector('.length').textContent = session && !running && field('to').value ? (same ? '0m' : C.duration(values().minutes)) : '';
        node.querySelector('.length').classList.toggle('bad', same);
        node.querySelector('[data-do="save"]').disabled = !valid();
      }

      function save() {
        if (!valid()) return;
        const v = values();
        const args = { id: task.id, kind, start: v.from, note: v.note };
        if (entry) args.entry = entry.id;
        if (kind === 'session' && !running) args.end = v.to;
        close();
        C.call('saveProgress', args).catch(() => {});
      }

      node.addEventListener('input', refresh);
      node.addEventListener('click', (event) => {
        const kindButton = event.target.closest('[data-kind]');
        if (kindButton) { kind = kindButton.dataset.kind; refresh(); return; }
        const button = event.target.closest('[data-do]');
        if (!button) return;
        if (button.dataset.do === 'save') save();
        else if (button.dataset.do === 'delete') { close(); C.call('deleteProgress', { entry: entry.id }); }
        else close();
      });
      node.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' && !event.isComposing && event.keyCode !== 229) { event.preventDefault(); save(); }
      });
      refresh();
    });
  };

  const entryOf = (node) => (C.state.detail ? C.state.detail.entries.find((item) => item.id === node.dataset.entry) : null);

  C.actions['log-time'] = (node) => C.openEntryEditor({ rect: node.getBoundingClientRect() }, null);
  C.actions['edit-entry'] = (node) => {
    const entry = entryOf(node);
    if (entry) C.openEntryEditor({ rect: node.getBoundingClientRect() }, entry);
  };
  C.entryMenu = function (node, event) {
    const entry = entryOf(node);
    if (!entry) return;
    C.openMenu({ x: event.clientX, y: event.clientY }, [
      { label: 'Edit…', action: () => C.openEntryEditor({ rect: node.getBoundingClientRect() }, entry) },
      entry.running ? { label: 'Stop Timer', action: () => C.call('stopTimer', { id: C.state.detail.id }) } : null,
      { separator: true },
      { label: 'Delete', danger: true, action: () => C.call('deleteProgress', { entry: entry.id }) },
    ]);
  };

  C.actions['notes-preview'] = () => {
    C.flushNotes();
    const task = C.state.detail;
    C.ui.notesPreview = C.ui.notesPreview === task.id ? null : task.id;
    C.render();
  };

  C.actions['detail-more'] = (node) => {
    const task = C.state.detail;
    const at = { rect: node.getBoundingClientRect(), align: 'end' };
    C.openMenu(at, [
      task.parentID ? null : { label: 'Add Subtask', hint: '⇧⌘S', action: () => C.addSubtask(task.id) },
      { label: task.deferAt ? 'Change Defer Date…' : 'Defer Until…', action: () => openDefer(at) },
      task.deferAt ? { label: 'Not Deferred', action: () => C.call('setDefer', { id: task.id }) } : null,
      { separator: true },
      { label: 'Delete Task', danger: true, action: () => C.call('delete', { ids: [task.id] }).then(() => C.call('inspect', {})) },
    ]);
  };

  function openDefer(at) {
    const task = C.state.detail;
    C.openDatePicker(at, {
      title: 'Defer Until',
      day: task.deferAt ? C.startOfDay(task.deferAt) : null,
      allowTime: false,
      clearLabel: 'Not Deferred',
      onChange: ({ day }) => C.call('setDefer', day == null ? { id: task.id } : { id: task.id, date: day }),
    });
  }
  C.actions['prop-defer'] = (node) => openDefer({ rect: node.getBoundingClientRect() });

  C.actions['prop-repeat'] = (node) => {
    const task = C.state.detail;
    const { choices, isUsual, often, until } = task.repeating;
    const at = { rect: node.getBoundingClientRect() };
    // How often and until when are chosen apart, and each keeps the other.
    const save = (rule, last) => {
      const d = last && new Date(last);
      return C.call('setRepeat', { id: task.id, rule: rule + (d ? ` until ${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}` : '') });
    };
    const set = (rule) => save(rule, until);
    C.openMenu(at, choices.map((choice) => ({ label: choice.label, checked: choice.on, action: () => set(choice.label) })).concat([
      { label: isUsual ? 'Custom…' : `Custom: ${often}`, checked: !isUsual, action: () => openRepeat(at, task, set) },
      task.repeat ? { separator: true } : null,
      task.repeat ? {
        label: until ? `Until ${new Date(until).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' })}` : 'Until…', checked: !!until,
        action: () => C.openDatePicker(at, {
          title: 'Repeat Until',
          day: until || null,
          allowTime: false,
          clearLabel: 'No End',
          onChange: ({ day }) => save(often, day),
        }),
      } : null,
      task.repeat ? { label: 'Don’t Repeat', action: () => C.call('setRepeat', { id: task.id }) } : null,
    ]));
  };

  // Every so many days, weeks on these days, months on this one, or years.
  // What is pressed is put into the words that could have been typed instead,
  // so that there is one reader of them.
  function openRepeat(at, task, set) {
    const names = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
    const now = Object.assign({}, task.repeating, { weekdays: new Set(task.repeating.weekdays) });
    const first = C.firstWeekday();
    C.openPopover(at, (node, close) => {
      node.classList.add('repeat-form');
      const plural = () => (now.every === 1 ? '' : 's');
      function draw() {
        let on = '';
        if (now.unit === 'week') {
          on = '<div class="weekday-row">' + [0, 1, 2, 3, 4, 5, 6].map((offset) => {
            const day = (first + offset) % 7;
            const date = new Date(2023, 0, 1 + day); // 2023-01-01 was a Sunday
            const chosen = now.weekdays.has(day + 1);
            return `<button type="button" class="${chosen ? 'on' : ''}" data-weekday="${day + 1}" aria-pressed="${chosen}" `
              + `title="${esc(date.toLocaleDateString(undefined, { weekday: 'long' }))}">`
              + `${esc(date.toLocaleDateString(undefined, { weekday: 'narrow' }))}</button>`;
          }).join('') + '</div>';
        } else if (now.unit === 'month') {
          on = '<div class="month-days">' + Array.from({ length: 30 }, (_, index) => index + 1).map((day) => (
            `<button type="button" class="${now.day === day ? 'on' : ''}" data-monthday="${day}">${day}</button>`)).join('')
            + `<button type="button" class="last${now.day === 31 ? ' on' : ''}" data-monthday="31">Last day</button></div>`
            + (now.day === 29 || now.day === 30 ? '<div class="hint">In a shorter month, its last day.</div>' : '');
        } else if (now.unit === 'year') {
          const date = new Date(2024, now.month - 1, now.day);
          on = `<div class="hint">On ${esc(date.toLocaleDateString(undefined, { month: 'long', day: 'numeric' }))}.</div>`;
        }
        node.innerHTML = `<div class="form-title">Repeat</div>`
          + `<div class="every-row"><span>Every</span>`
          + `<input type="number" name="every" min="1" max="999" inputmode="numeric" value="${now.every}" aria-label="How many">`
          + `<select name="unit" aria-label="Of what">${['day', 'week', 'month', 'year'].map((unit) => (
            `<option value="${unit}"${unit === now.unit ? ' selected' : ''}>${unit}${plural()}</option>`)).join('')}</select></div>`
          + on
          + `<div class="form-buttons"><span class="spacer"></span><button type="button" class="pill-btn on" data-do="done">Done</button></div>`;
      }
      function phrase() {
        const every = now.every === 1 ? `every ${now.unit}` : `every ${now.every} ${now.unit}s`;
        if (now.unit === 'week') return `${every} on ${[...now.weekdays].sort().map((day) => names[day - 1]).join(', ')}`;
        if (now.unit === 'month') return `${every} on the ${now.day === 31 ? 'last day' : now.day}`;
        if (now.unit === 'year') return `${every} on ${now.month}/${now.day}`;
        return every;
      }
      node.addEventListener('input', (event) => {
        if (event.target.name !== 'every') return;
        now.every = C.clamp(parseInt(event.target.value, 10) || 1, 1, 999);
        for (const option of node.querySelectorAll('option')) option.textContent = option.value + plural();
      });
      node.addEventListener('change', (event) => {
        if (event.target.name === 'unit') { now.unit = event.target.value; draw(); }
      });
      node.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' && event.target.name === 'every') { close(); set(phrase()); }
      });
      node.addEventListener('click', (event) => {
        const button = event.target.closest('button');
        if (!button) return;
        if (button.dataset.weekday) {
          const day = Number(button.dataset.weekday);
          // At least one: a week on no days is never.
          if (!now.weekdays.delete(day)) now.weekdays.add(day);
          else if (!now.weekdays.size) now.weekdays.add(day);
          draw();
        } else if (button.dataset.monthday) {
          now.day = Number(button.dataset.monthday);
          draw();
        } else if (button.dataset.do === 'done') {
          close();
          set(phrase());
        }
      });
      draw();
    });
  }

  C.actions['prop-status'] = (node) => {
    const task = C.state.detail;
    C.openMenu({ rect: node.getBoundingClientRect() }, statuses.map((status) => ({
      label: status.title, icon: status.icon, checked: task.status === status.id || undefined,
      action: () => C.call('setStatus', { ids: [task.id], status: status.id }),
    })));
  };

  // What the picker shows is what the task should become: no day, a day
  // with no time on it, or a day and a time. A task that already has a block
  // keeps the block's length when only its start moves.
  C.applyWhen = function (task, day, minutes) {
    const ids = [task.id];
    if (day == null) return C.call('setWhen', { ids });
    if (minutes == null) return C.call('setWhen', { ids, date: day, time: false });
    const start = C.atMinutes(day, minutes);
    if (task.block) {
      if (start === task.block.start) return Promise.resolve();
      return C.call('setBlockInterval', { id: task.block.id, start, end: start + (task.block.end - task.block.start), kind: 'move' });
    }
    return C.call('setWhen', { ids, date: start, time: true });
  };

  C.actions['prop-when'] = (node) => {
    const task = C.state.detail;
    const id = task.id;
    C.openDatePicker({ rect: node.getBoundingClientRect() }, {
      day: task.block ? C.startOfDay(task.block.start) : (task.dueAt ? C.startOfDay(task.dueAt) : null),
      // The picker starts on the block's own hour, so choosing another day
      // moves the block there and leaves the hour alone.
      minutes: task.block ? Math.round(C.minutesInto(task.block.start)) : null,
      allowTime: true,
      // Read again each time: the first choice has usually changed the task
      // by the time the second is made.
      onChange: ({ day, minutes }) => C.applyWhen(C.state.detail && C.state.detail.id === id ? C.state.detail : task, day, minutes),
    });
  };

  C.actions['prop-estimate'] = (node) => {
    const task = C.state.detail;
    const ids = [task.id];
    C.openMenu({ rect: node.getBoundingClientRect() }, [15, 30, 45, 60, 90, 120].map((minutes) => ({
      label: C.duration(minutes), checked: task.estimate === minutes, action: () => C.call('setEstimate', { ids, minutes }),
    })).concat([
      { input: { placeholder: 'Other: 20m, 2h 30m', submit: (text) => C.call('setEstimateText', { ids, text }) } },
      task.block || !task.estimate ? null : { separator: true },
      task.block || !task.estimate ? null : { label: 'No Estimate', action: () => C.call('setEstimate', { ids }) },
    ]));
  };

  C.actions['prop-project'] = (node) => {
    const task = C.state.detail;
    const ids = [task.id];
    const current = task.project ? task.project.id : null;
    C.openMenu({ rect: node.getBoundingClientRect() }, [
      { label: 'No Project', checked: !current, action: () => C.call('setProject', { ids }) },
      C.state.sidebar.projects.length ? { separator: true } : null,
    ].concat(C.state.sidebar.projects.map((project) => ({
      label: project.name, color: project.color, checked: project.id === current || undefined,
      action: () => C.call('setProject', { ids, project: project.id }),
    }))));
  };

  C.actions['prop-priority'] = (node) => {
    const task = C.state.detail;
    C.openMenu({ rect: node.getBoundingClientRect() }, priorities.map((label, priority) => ({
      label, checked: task.priority === priority, action: () => C.call('setPriority', { ids: [task.id], priority }),
    })));
  };

  C.actions['prop-tags'] = (node) => {
    const task = C.state.detail;
    const ids = [task.id];
    const has = new Set(task.tags.map((tag) => tag.id));
    C.openMenu({ rect: node.getBoundingClientRect() }, C.state.sidebar.tags.map((tag) => ({
      label: '#' + tag.name, checked: has.has(tag.id), action: () => C.call('toggleTag', { ids, tag: tag.id }),
    })).concat([
      C.state.sidebar.tags.length ? { separator: true } : null,
      { input: { placeholder: 'New tag', submit: (name) => C.call('addTagNamed', { ids, name: name.replace(/^#/, '') }) } },
    ]));
  };
})();
