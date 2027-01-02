// ⌘K: one field that finds a task, goes to a list, or does something.
//
// Tasks are looked for by the app, which has all of them; the page has only
// the list that is on screen. Lists and commands are already here. It is a
// popover (menu.js), so a press elsewhere, Escape and the window losing focus
// put it away as they would any menu.

(function () {
  const esc = C.esc;
  let open = null;   // {input, results, items, hot, moved, found, answered, go}

  // ---- What there is besides tasks -----------------------------------------

  const act = (name) => () => C.actions[name]({ dataset: {} });
  const layout = (id) => () => C.actions['set-layout']({ dataset: { layout: id } });
  // Something on the calendar is no use to somebody who cannot see it.
  const onCalendar = (then) => () => {
    if (C.ui.layout === 'list') layout(C.phone() ? 'calendar' : 'split')();
    then();
  };
  // Under the calendar's title, once that is where it is going to be.
  C.showDate = () => {
    const opening = C.ui.layout === 'list';
    onCalendar(() => setTimeout(C.goToDate, opening ? 320 : 0))();
  };
  // A new project or tag is named where it will be, in the sidebar.
  const inSidebar = (then) => () => {
    if (C.squeezed()) C.ui.sidebarOver = true;
    else if (!C.ui.sidebar) act('toggle-sidebar')();
    then();
  };
  const inWindow = (name) => () => window.webkit.messageHandlers.cadence.postMessage({ action: 'window.open', args: { name } });

  function commands() {
    const { query } = C.state;
    const all = [
      { label: 'New Task', icon: 'plus', hint: '⌘N', run: () => C.focusComposer() },
      { label: 'New Project', icon: 'folder', run: inSidebar(act('new-project')) },
      { label: 'New Tag', icon: 'tag', run: inSidebar(act('new-tag')) },
      { label: 'Go to Today on the Calendar', icon: 'calendar', words: 'now', run: onCalendar(() => C.call('calendar', { today: true })) },
      { label: 'Go to Date…', icon: 'calendar', words: 'jump month year calendar day', hint: '⌥⌘T', run: C.showDate },
    ];
    for (const scale of C.state.calendar.scales) {
      all.push({ label: `Calendar: ${scale.title}`, icon: 'calendar', words: 'view show', run: onCalendar(() => C.setScale(scale.id)) });
    }
    if (C.ui.layout !== 'list') all.push({ label: 'Show Only the List', icon: 'list', words: 'layout view hide calendar', run: layout('list') });
    if (C.ui.layout !== 'split' && !C.phone()) all.push({ label: 'Show List and Calendar', icon: 'split', words: 'layout view split', run: layout('split') });
    if (C.ui.layout !== 'calendar') all.push({ label: 'Show Only the Calendar', icon: 'calendar', words: 'layout view hide list', run: layout('calendar') });
    if (!C.phone()) {
      all.push({ label: C.sidebarDocked() ? 'Hide Sidebar' : 'Show Sidebar', icon: 'sidebar', hint: '⌃⌘S', run: act('toggle-sidebar') });
    }
    if (!C.state.review) {
      all.push({
        label: query.showsCompleted ? 'Hide Completed Tasks' : 'Show Completed Tasks', icon: 'done', words: 'done finished',
        run: () => C.call('setShowsCompleted', { value: !query.showsCompleted }),
      });
    }
    all.push(
      { label: 'Undo', hint: '⌘Z', run: () => C.call('undo') },
      { label: 'Redo', hint: '⇧⌘Z', run: () => C.call('redo') },
    );
    if (C.notifications()) {
      all.push({ label: C.notifications() === 'on' ? 'Turn Off Notifications Here' : 'Turn On Notifications Here', icon: 'bell', words: 'remind alert push', run: act('notifications') });
    }
    if (C.inApp) {
      all.push(
        { label: 'Time Report', icon: 'clock', words: 'tracked hours', hint: '⇧⌘R', run: inWindow('report') },
        { label: 'Settings', words: 'preferences devices storage', hint: '⌘,', run: inWindow('settings') },
      );
    }
    return all;
  }

  function lists() {
    const { smart, projects, tags } = C.state.sidebar;
    const go = (key) => () => { if (key !== C.state.query.selection) C.call('setSelection', { key }); if (C.ui.layout === 'calendar') layout(C.phone() ? 'list' : 'split')(); };
    return [
      ...smart.map((list) => ({ label: list.title, icon: C.smartIcons[list.id] || 'list', color: list.color, count: list.count, run: go(list.key), smart: true })),
      ...projects.map((project) => ({ label: project.name, sigil: '@', dot: project.color, count: project.count, run: go(project.key) })),
      ...tags.map((tag) => ({ label: '#' + tag.name, sigil: '#', dot: tag.color, count: tag.count, run: go(tag.key) })),
    ];
  }

  // Every word typed begins a word of it. Commands are few and their names are
  // ordinary words, and "in" found in the middle of five of them is noise.
  // Chinese has no spaces to begin after, so there a word may begin anywhere.
  function matches(name, words) {
    const text = name.toLowerCase();
    return words.every((word) => {
      for (let at = text.indexOf(word); at >= 0; at = text.indexOf(word, at + 1)) {
        if (at === 0 || !/[\p{L}\p{N}]/u.test(text[at - 1]) || /[^\u0000-\u024f]/.test(word[0])) return true;
      }
      return false;
    });
  }

  // ---- What is offered for what has been typed -------------------------------

  const wordsOf = (text) => text.toLowerCase().split(/\s+/).filter(Boolean);

  function groups() {
    const words = wordsOf(open.input.value);
    if (!words.length) {
      return [
        { title: 'Go to', items: lists().filter((list) => list.smart) },
        { title: 'Do', items: commands() },
      ];
    }
    const named = (list) => matches((list.sigil === '@' ? '@' : '') + list.label, words);
    const tasks = open.found.tasks.map((task) => ({ task, run: () => C.call('inspect', { id: task.id }) }));
    return [
      { title: 'Lists', items: lists().filter(named).slice(0, 6) },
      { title: 'Tasks', items: tasks, more: open.found.more },
      { title: 'Do', items: commands().filter((command) => matches(`${command.label} ${command.words || ''}`, words)).slice(0, 6) },
    ];
  }

  function marked(text, words) {
    const wanted = words.map((word) => word.replace(/^[#@](?=.)/, '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|');
    if (!wanted) return esc(text);
    return String(text).split(new RegExp(`(${wanted})`, 'gi')).map((part, index) => (index % 2 ? `<b>${esc(part)}</b>` : esc(part))).join('');
  }

  function rowHTML(item, index, words) {
    const on = index === open.hot;
    const start = `<div class="pal-item${on ? ' hot' : ''}${item.task && item.task.closed ? ' closed' : ''}" id="pal-${index}" data-index="${index}" role="option" aria-selected="${on}">`;
    if (!item.task) {
      const mark = item.dot ? `<i class="dot" style="--c:${esc(item.dot)}"></i>` : (item.icon ? C.icon(item.icon, 15) : '');
      return start + `<span class="mark"${item.color ? ` style="color:${esc(item.color)}"` : ''}>${mark}</span>`
        + `<span class="text"><span class="name">${marked(item.label, words)}</span></span>`
        + (item.count ? `<span class="aside">${item.count}</span>` : '')
        + (item.hint && C.mac ? `<span class="aside keys">${item.hint}</span>` : '')
        + `</div>`;
    }
    const { task } = item;
    const glyph = { done: 'done', cancelled: 'cancelled', doing: 'doing' }[task.status] || 'todo';
    const under = task.excerpt ? marked(task.excerpt, words) : (task.parent ? `in ${esc(task.parent)}` : '');
    return start + `<span class="mark">${C.icon(glyph, 15)}</span>`
      + `<span class="text"><span class="name">${marked(task.title, words)}</span>${under ? `<span class="under">${under}</span>` : ''}</span>`
      + (task.project ? `<span class="aside project"><i class="dot" style="--c:${esc(task.project.color)}"></i><span>${esc(task.project.name)}</span></span>` : '')
      + (task.day ? `<span class="aside day ${esc(task.day.tone)}">${esc(task.day.text)}</span>` : '')
      + `</div>`;
  }

  function draw() {
    const words = wordsOf(open.input.value);
    const shown = groups().filter((group) => group.items.length);
    open.items = shown.flatMap((group) => group.items);
    // Until an arrow has been pressed the first is the one meant, whatever
    // arrives above it.
    open.hot = open.moved ? C.clamp(open.hot, 0, open.items.length - 1) : 0;
    let index = 0;
    const html = shown.map((group) => (
      `<div role="group" aria-label="${group.title}"><div class="menu-head">${group.title}</div>`
      + group.items.map((item) => rowHTML(item, index++, words)).join('')
      + (group.more ? '<div class="menu-note">There are more. Another word would narrow it down.</div>' : '')
      + `</div>`)).join('');
    const nothing = open.answered === open.input.value ? 'Nothing found.' : '';
    open.results.innerHTML = html || (nothing && `<div class="pal-none">${nothing}</div>`);
    open.input.setAttribute('aria-activedescendant', open.items.length ? `pal-${open.hot}` : '');
  }

  function heat(index, scroll) {
    open.hot = index;
    open.results.querySelectorAll('.pal-item').forEach((node, at) => {
      node.classList.toggle('hot', at === index);
      node.setAttribute('aria-selected', String(at === index));
      // The first takes its heading along, or the heading is never seen again.
      if (scroll && at === index) (index === 0 ? node.parentNode : node).scrollIntoView({ block: index === 0 ? 'start' : 'nearest' });
    });
    open.input.setAttribute('aria-activedescendant', `pal-${index}`);
  }

  // ---- Looking --------------------------------------------------------------

  // One question at a time and then the latest one: across a network, letters
  // typed faster than they are answered must not queue up.
  async function look() {
    const mine = open;
    if (mine.asking) return;
    mine.asking = true;
    while (open === mine && mine.answered !== mine.input.value) {
      const text = mine.input.value;
      let found = { tasks: [], more: false };
      try {
        if (text.trim()) found = await C.call('search', { text });
      } catch (_) { /* said already, in a toast */ }
      if (open !== mine) return;
      mine.found = found;
      mine.answered = text;
      draw();
    }
    mine.asking = false;
    if (mine.go) { mine.go = false; choose(mine.hot); }
  }

  function typed() {
    open.moved = false;
    open.go = false;
    if (!open.input.value.trim()) { open.found = { tasks: [], more: false }; open.answered = open.input.value; }
    draw();
    open.results.scrollTop = 0;
    look();
  }

  function choose(index) {
    const item = open.items[index];
    if (!item) return;
    C.closeMenu();
    open = null;
    item.run();
  }

  function key(event) {
    event.stopPropagation();
    // Return and the arrows are the input method's while it has a word open.
    if (event.isComposing || event.keyCode === 229) return;
    const step = { ArrowDown: 1, ArrowUp: -1 }[event.key]
      || (event.ctrlKey && { n: 1, p: -1 }[event.key]) || 0;
    if (step) {
      if (open.items.length) {
        open.moved = true;
        heat((open.hot + step + open.items.length) % open.items.length, true);
      }
    } else if (event.key === 'Enter') {
      // Typed and entered faster than it was looked for: what is on screen is
      // the answer to fewer letters, so it waits for its own.
      if (open.answered !== open.input.value && !open.moved) open.go = true;
      else choose(open.hot);
    } else if (event.key === 'Escape') {
      const back = open.from;
      C.closeMenu();
      open = null;
      if (back && back.isConnected) back.focus();
    } else if (event.metaKey && ['k', 'f'].includes(event.key.toLowerCase())) {
      open.input.select();
    } else return;
    event.preventDefault();
  }

  C.openPalette = function () {
    if (!C.state) return;
    // ⌘K can be told twice, by the menu bar and by the key itself.
    if (open && open.input.isConnected) { open.input.focus(); open.input.select(); return; }
    const from = document.activeElement;
    const width = C.phone() ? innerWidth - 16 : Math.min(580, innerWidth - 32);
    const top = C.phone() ? 8 : Math.max(16, Math.round(innerHeight * 0.13));
    C.openPopover({ x: (innerWidth - width) / 2, y: top }, (node) => {
      node.classList.add('palette');
      node.style.width = width + 'px';
      node.setAttribute('aria-label', 'Search');
      node.innerHTML = `<div class="pal-field">${C.icon('search', 17)}`
        + `<input type="text" role="combobox" aria-expanded="true" aria-controls="pal-results" aria-label="Search" `
        + `placeholder="Find a task, a list or a command" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" enterkeyhint="go"></div>`
        + `<div class="pal-results" id="pal-results" role="listbox"></div>`;
      open = {
        input: node.querySelector('input'), results: node.querySelector('.pal-results'),
        items: [], hot: 0, moved: false, found: { tasks: [], more: false }, answered: '', from,
      };
      draw();
      open.input.addEventListener('input', typed);
      open.input.addEventListener('keydown', key);
      const at = (event) => { const row = event.target.closest('.pal-item'); return row ? Number(row.dataset.index) : -1; };
      // Moved, not entered: the list scrolling under a still pointer is not
      // somebody pointing at something.
      open.results.addEventListener('pointermove', (event) => {
        const index = at(event);
        if (event.pointerType === 'mouse' && index >= 0 && index !== open.hot) { open.moved = true; heat(index, false); }
      });
      open.results.addEventListener('mousedown', (event) => event.preventDefault());
      open.results.addEventListener('click', (event) => { const index = at(event); if (index >= 0) choose(index); });
    });
    // Even under a finger, where a popover leaves the keyboard down: here
    // typing is all there is to do.
    open.input.focus();
  };
})();
