// Popup menus.
//
// Built by hand in `#layer`, outside the morphed tree: a menu is transient,
// owns the keyboard while it is up, and should not be redrawn because a timer
// ticked underneath it.
//
// An item is one of:
//   { label, action, icon?, checked?, danger?, disabled?, hint? }
//   { label, children: [...] }            a submenu
//   { separator: true } | { heading } | { note }
//   { swatches: [hex], selected, pick }   a row of colours
//   { input: { placeholder, value?, submit } }

(function () {
  const layer = () => document.getElementById('layer');
  let stack = [];

  C.menuOpen = () => stack.length > 0;

  C.closeMenu = function (fromDepth = 0) {
    while (stack.length > fromDepth) stack.pop().node.remove();
  };

  // `at` is {x, y}, or {rect, side: 'below' | 'right'}.
  C.openMenu = function (at, items, depth = 0) {
    C.closeMenu(depth);
    const node = document.createElement('div');
    node.className = 'menu';
    node.setAttribute('role', 'menu');
    const entry = { node, items, hot: -1 };

    items.forEach((item, index) => {
      if (!item) return;
      let row;
      if (item.separator) {
        row = element('div', 'menu-sep');
      } else if (item.heading) {
        row = element('div', 'menu-head', item.heading);
      } else if (item.note) {
        row = element('div', 'menu-note', item.note);
      } else if (item.swatches) {
        row = element('div', 'menu-swatches');
        for (const hex of item.swatches) {
          const swatch = element('button', hex.toLowerCase() === (item.selected || '').toLowerCase() ? 'on' : '');
          swatch.style.setProperty('--c', hex);
          swatch.addEventListener('click', () => { C.closeMenu(); item.pick(hex); });
          row.appendChild(swatch);
        }
      } else if (item.build) {
        // Something that is pressed more than once before it is finished with.
        row = element('div', 'menu-build');
        item.build(row, () => C.closeMenu());
      } else if (item.input) {
        row = element('div', 'menu-input');
        const field = document.createElement('input');
        field.type = 'text';
        field.placeholder = item.input.placeholder || '';
        field.value = item.input.value || '';
        field.addEventListener('keydown', (event) => {
          event.stopPropagation();
          if (event.key === 'Enter' && !event.isComposing) {
            const value = field.value.trim();
            C.closeMenu();
            if (value) item.input.submit(value);
          } else if (event.key === 'Escape') {
            C.closeMenu();
          }
        });
        row.appendChild(field);
        entry.field = entry.field || field;
      } else {
        row = element('div', 'menu-item' + (item.danger ? ' danger' : '') + (item.disabled ? ' off' : ''));
        row.dataset.index = index;
        row.setAttribute('role', item.checked === undefined ? 'menuitem' : 'menuitemcheckbox');
        if (item.checked !== undefined) row.setAttribute('aria-checked', String(!!item.checked));
        if (item.disabled) row.setAttribute('aria-disabled', 'true');
        if (item.children) row.setAttribute('aria-haspopup', 'menu');
        const mark = element('span', 'mark');
        if (item.checked) mark.innerHTML = C.icon('check', 13);
        else if (item.icon) mark.innerHTML = C.icon(item.icon, 14);
        else if (item.color) { mark.innerHTML = '<i class="dot"></i>'; mark.firstChild.style.setProperty('--c', item.color); }
        if (item.checked !== undefined || item.icon || item.color || items.some((other) => other && (other.checked !== undefined || other.icon || other.color))) {
          row.appendChild(mark);
        }
        row.appendChild(element('span', 'label', item.label));
        if (item.hint) row.appendChild(element('span', 'hint-key', item.hint));
        if (item.children) {
          const arrow = element('span', 'hint-key');
          arrow.innerHTML = C.icon('chevronRight', 12);
          row.appendChild(arrow);
        }
        row.addEventListener('pointerenter', () => setHot(entry, index, true));
        row.addEventListener('click', () => choose(entry, index));
      }
      node.appendChild(row);
    });

    layer().appendChild(node);
    place(node, at);
    stack.push(entry);
    if (entry.field && depth === 0 && items.every((item) => !item || !item.label || item.input)) {
      entry.field.focus();
    }
    return node;
  };

  // A small form in the same layer and the same stack as a menu, so it is
  // dismissed the same ways: a press elsewhere, Escape, the window losing
  // focus. `build(node, close)` fills it in.
  C.openPopover = function (at, build) {
    C.closeMenu();
    const node = document.createElement('div');
    node.className = 'menu popover';
    node.setAttribute('role', 'dialog');
    // Keys typed in a form are the form's: not the menu's arrows, and not the
    // page's shortcuts underneath, where ⌫ deletes the selected task.
    node.addEventListener('keydown', (event) => {
      event.stopPropagation();
      if (event.key === 'Escape') { event.preventDefault(); C.closeMenu(); }
    });
    build(node, () => C.closeMenu());
    layer().appendChild(node);
    place(node, at);
    stack.push({ node, items: [], hot: -1, custom: true });
    const first = node.querySelector('[autofocus]') || node.querySelector('input, textarea');
    // Not under a finger: a caret there brings the keyboard up over the days
    // that were about to be tapped.
    if (first && !C.phone() && !matchMedia('(hover: none)').matches) first.focus();
    return node;
  };

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function place(node, at) {
    const width = node.offsetWidth;
    const height = node.offsetHeight;
    let x, y;
    if (at.rect) {
      if (at.side === 'right') {
        x = at.rect.right + 2;
        y = at.rect.top - 5;
        if (x + width > innerWidth - 8) x = at.rect.left - width - 2;
      } else {
        x = at.align === 'end' ? at.rect.right - width : at.rect.left;
        y = at.rect.bottom + 4;
        if (y + height > innerHeight - 8) y = Math.max(8, at.rect.top - height - 4);
      }
    } else {
      x = at.x;
      y = at.y;
    }
    node.style.left = C.clamp(x, 8, Math.max(8, innerWidth - width - 8)) + 'px';
    node.style.top = C.clamp(y, 8, Math.max(8, innerHeight - height - 8)) + 'px';
  }

  let submenuTimer = null;
  function setHot(entry, index, fromPointer) {
    const depth = stack.indexOf(entry);
    entry.hot = index;
    for (const row of entry.node.querySelectorAll('.menu-item')) {
      row.classList.toggle('hot', Number(row.dataset.index) === index);
    }
    clearTimeout(submenuTimer);
    const item = entry.items[index];
    if (item && item.children) {
      const open = () => {
        const row = entry.node.querySelector(`.menu-item[data-index="${index}"]`);
        if (row) C.openMenu({ rect: row.getBoundingClientRect(), side: 'right' }, item.children, depth + 1);
      };
      if (fromPointer) submenuTimer = setTimeout(open, 120); else open();
    } else if (fromPointer) {
      submenuTimer = setTimeout(() => C.closeMenu(depth + 1), 160);
    }
  }

  function choose(entry, index) {
    const item = entry.items[index];
    if (!item || item.disabled) return;
    if (item.children) return setHot(entry, index, false);
    C.closeMenu();
    if (item.action) item.action();
  }

  function selectable(entry) {
    return entry.items
      .map((item, index) => (item && item.label && !item.disabled ? index : -1))
      .filter((index) => index >= 0);
  }

  // The menu owns the keyboard while it is open.
  document.addEventListener('keydown', (event) => {
    if (!stack.length) return;
    if (event.target && event.target.closest && event.target.closest('.menu-input')) return;
    const entry = stack[stack.length - 1];
    if (entry.custom) {
      // Focus is normally inside it and its own listener answers. This is for
      // when it is not: Escape still closes, and nothing reaches the page.
      if (!entry.node.contains(event.target)) {
        if (event.key === 'Escape') C.closeMenu();
        event.preventDefault();
        event.stopPropagation();
      }
      return;
    }
    const choices = selectable(entry);
    const at = choices.indexOf(entry.hot);
    let handled = true;
    switch (event.key) {
      case 'ArrowDown': setHot(entry, choices[(at + 1) % choices.length], false); C.closeMenu(stack.indexOf(entry) + 1); break;
      case 'ArrowUp': setHot(entry, choices[(at - 1 + choices.length) % choices.length], false); C.closeMenu(stack.indexOf(entry) + 1); break;
      case 'ArrowRight': {
        const item = entry.items[entry.hot];
        if (item && item.children) {
          setHot(entry, entry.hot, false);
          const sub = stack[stack.length - 1];
          if (sub !== entry) setHot(sub, selectable(sub)[0], false);
        }
        break;
      }
      case 'ArrowLeft': if (stack.length > 1) C.closeMenu(stack.length - 1); break;
      case 'Enter': if (entry.hot >= 0) choose(entry, entry.hot); break;
      case 'Escape': C.closeMenu(); break;
      default: handled = false;
    }
    if (handled) { event.preventDefault(); event.stopPropagation(); }
  }, true);

  document.addEventListener('pointerdown', (event) => {
    if (stack.length && !event.target.closest('.menu')) {
      C.closeMenu();
      // The press that dismisses a menu is not also a press on what is under it.
      event.stopPropagation();
      event.preventDefault();
      C.swallowClick = true;
      setTimeout(() => { C.swallowClick = false; }, 0);
    }
  }, true);

  window.addEventListener('blur', () => C.closeMenu());
  window.addEventListener('resize', () => C.closeMenu());
})();
