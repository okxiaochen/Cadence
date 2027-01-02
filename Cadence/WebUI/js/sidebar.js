// The sidebar: smart lists, projects, tags.

(function () {
  const esc = C.esc;
  const smartIcons = C.smartIcons = { today: 'star', upcoming: 'upcoming', anytime: 'tray', stalled: 'hourglass', review: 'review', logbook: 'done' };

  function item({ key, glyph, color, name, count, on, drop, extra = '' }) {
    return `<div class="sb-item${on ? ' on' : ''}${drop ? ' drop' : ''}" data-key="${esc(key)}" `
      + `role="link" aria-label="${esc(name + (count ? `, ${count}` : ''))}"${on ? ' aria-current="page"' : ''} `
      + `data-list="${esc(key)}" data-action="pick-list" ${extra} style="--c:${esc(color)}">`
      + `<span class="glyph">${glyph}</span>`
      + `<span class="name">${esc(name)}</span>`
      + (count ? `<span class="count">${count}</span>` : '')
      + `</div>`;
  }

  // A row that is a text field: naming a new project or tag, or renaming one.
  // In the list, where the thing will be, rather than in a sheet over it.
  function editor(editing) {
    // The colours sit under the name while it is being typed, so a project
    // is made in its colour instead of being made blue and corrected. They
    // keep the caret where it is: picking one is not leaving the field.
    return `<div class="sb-edit" data-key="edit" style="--c:${esc(editing.color)}">`
      + `<div class="sb-item editing">`
      + `<span class="glyph"><i class="dot"></i></span>`
      + `<input type="text" data-role="sb-edit" value="${esc(editing.name)}" `
      + `placeholder="${editing.kind === 'project' ? 'Project name' : 'Tag name'}" spellcheck="false">`
      + `</div>`
      + `<div class="sb-swatches" data-keep-focus>${C.state.sidebar.palette.map((hex) => (
        `<button class="${hex.toLowerCase() === (editing.color || '').toLowerCase() ? 'on' : ''}" data-action="sb-color" data-color="${esc(hex)}" `
        + `style="--c:${esc(hex)}" title="${esc(hex)}" tabindex="-1"></button>`)).join('')}</div>`
      + `</div>`;
  }

  C.renderSidebar = function () {
    const { sidebar, query } = C.state;
    const ui = C.ui;
    const selected = query.selection;
    const target = C.dragTarget && C.dragTarget.kind === 'list' ? C.dragTarget.key : null;
    const editing = ui.editing;

    const smart = sidebar.smart.map((list) => item({
      key: list.key,
      glyph: C.icon(smartIcons[list.id] || 'list', 15),
      color: list.color,
      name: list.title,
      count: list.count,
      on: list.key === selected,
      drop: list.key === target,
    })).join('');

    const projects = sidebar.projects.map((project) => (
      editing && editing.kind === 'project' && editing.id === project.id
        ? editor(editing)
        : item({
          key: project.key,
          glyph: '<i class="dot"></i>',
          color: project.color,
          name: project.name,
          count: project.count,
          on: project.key === selected,
          drop: project.key === target,
          extra: `data-menu="project" data-id="${esc(project.id)}"`,
        })
    )).join('');

    // Tags with nothing in them fold away, except the one being looked at.
    const shown = [];
    let folded = 0;
    for (const tag of sidebar.tags) {
      if (ui.unusedTags || tag.count > 0 || tag.key === selected
        || (editing && editing.kind === 'tag' && editing.id === tag.id)) shown.push(tag);
      else folded += 1;
    }
    const tags = shown.map((tag) => (
      editing && editing.kind === 'tag' && editing.id === tag.id
        ? editor(editing)
        : item({
          key: tag.key,
          glyph: '<i class="dot"></i>',
          color: tag.color,
          name: '#' + tag.name,
          count: tag.count,
          on: tag.key === selected,
          drop: tag.key === target,
          extra: `data-menu="tag" data-id="${esc(tag.id)}"`,
        })
    )).join('');

    const adding = (kind, label) => (
      editing && editing.kind === kind && !editing.id
        ? editor(editing)
        : `<div class="sb-item quiet" data-key="new-${kind}" data-action="new-${kind}">`
          + `<span class="glyph">${C.icon('plus', 13)}</span><span class="name">${label}</span></div>`
    );

    return `<aside class="sidebar" data-key="sidebar">`
      + `<div class="sb-head" data-chrome>`
      + `<button class="icon-btn" data-action="search" title="Search (⌘K)">${C.icon('search')}</button>`
      + `<button class="icon-btn" data-action="toggle-sidebar" title="Hide sidebar (⌃⌘S)">${C.icon('sidebar')}</button>`
      + `</div>`
      + `<nav class="sb-scroll">`
      + `<div class="sb-group">${smart}</div>`
      + `<div class="sb-group"><div class="sb-title">PROJECTS</div>${projects}${adding('project', 'New Project')}</div>`
      + `<div class="sb-group"><div class="sb-title">TAGS</div>${tags}`
      + (folded ? `<div class="sb-item quiet" data-key="unused" data-action="show-unused-tags" title="Tags with nothing in them">`
        + `<span class="glyph">${C.icon('more', 13)}</span><span class="name">${folded} unused</span></div>` : '')
      + adding('tag', 'New Tag')
      + `</div>`
      + C.renderNotifications()
      + `</nav>`
      + `<div class="sb-resize" data-resize="sidebar"></div>`
      + `</aside>`;
  };

  // ---- Actions -------------------------------------------------------------

  C.actions = C.actions || {};

  C.actions['pick-list'] = (node) => {
    if (C.ui.sidebarOver) { C.ui.sidebarOver = false; C.invalidate(); }
    if (node.dataset.list !== C.state.query.selection) C.call('setSelection', { key: node.dataset.list });
  };

  C.actions.search = () => {
    if (C.ui.sidebarOver) { C.ui.sidebarOver = false; C.render(); }
    C.openPalette();
  };

  C.actions['toggle-sidebar'] = () => {
    // With no room to sit beside the content it slides over it instead, and
    // that is a moment's state, not a setting: nothing is saved.
    if (C.squeezed()) {
      C.ui.sidebarOver = !C.ui.sidebarOver;
      C.render();
      return;
    }
    C.ui.sidebar = !C.ui.sidebar;
    C.render();
    C.keepArrangement('setSidebar', { value: C.ui.sidebar });
  };

  C.actions['show-unused-tags'] = () => { C.ui.unusedTags = true; C.invalidate(); };
  C.actions['sb-color'] = (node) => {
    if (!C.ui.editing) return;
    C.ui.editing.color = node.dataset.color;
    C.render();
  };

  // ↑ and ↓ walk the lists once the sidebar is where the last press was.
  // The list asked for is remembered until the app has caught up, so a key
  // held down walks on from where it has got to and not from where the last
  // state to arrive says it was.
  let headed = null;
  let headedTimer = null;
  C.moveList = function (delta) {
    const keys = Array.from(document.querySelectorAll('.sidebar .sb-item[data-list]')).map((node) => node.dataset.list);
    if (!keys.length) return;
    const from = headed && keys.includes(headed) ? headed : C.state.query.selection;
    const at = keys.indexOf(from);
    const next = C.clamp(at < 0 ? 0 : at + delta, 0, keys.length - 1);
    if (keys[next] === from) return;
    headed = keys[next];
    clearTimeout(headedTimer);
    headedTimer = setTimeout(() => { headed = null; }, 600);
    C.call('setSelection', { key: keys[next] });
    const node = document.querySelector(`.sidebar .sb-item[data-list="${CSS.escape(keys[next])}"]`);
    if (node) node.scrollIntoView({ block: 'nearest' });
  };

  function beginEdit(kind, id, name, color) {
    C.ui.editing = { kind, id, name, color };
    if (kind === 'tag') C.ui.unusedTags = C.ui.unusedTags || false;
    C.render();
    const field = document.querySelector('[data-role="sb-edit"]');
    if (field) { field.focus(); field.select(); }
  }

  C.actions['new-project'] = () => beginEdit('project', null, '', C.state.sidebar.palette[0]);
  C.actions['new-tag'] = () => beginEdit('tag', null, '', C.state.sidebar.palette[0]);

  C.commitSidebarEdit = function (field, cancel) {
    const editing = C.ui.editing;
    if (!editing) return;
    C.ui.editing = null;
    const name = field.value.trim();
    if (!cancel && name) {
      if (editing.id) {
        C.call(editing.kind === 'project' ? 'updateProject' : 'updateTag', { id: editing.id, name, color: editing.color });
      } else {
        C.call(editing.kind === 'project' ? 'createProject' : 'createTag', { name, color: editing.color });
      }
    }
    C.invalidate();
  };

  C.sidebarMenu = function (node, event) {
    const kind = node.dataset.menu;
    const id = node.dataset.id;
    const source = kind === 'project' ? C.state.sidebar.projects : C.state.sidebar.tags;
    const record = source.find((entry) => entry.id === id);
    if (!record) return;
    const update = kind === 'project' ? 'updateProject' : 'updateTag';
    C.openMenu({ x: event.clientX, y: event.clientY }, [
      { label: 'Rename', action: () => beginEdit(kind, id, record.name, record.color) },
      { separator: true },
      { swatches: C.state.sidebar.palette, selected: record.color, pick: (color) => C.call(update, { id, color }) },
      { separator: true },
      {
        label: kind === 'project' ? 'Delete Project' : 'Delete Tag',
        danger: true,
        action: () => C.call(kind === 'project' ? 'deleteProject' : 'deleteTag', { id }),
      },
    ]);
  };
})();
