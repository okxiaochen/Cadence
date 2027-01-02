// Picking a day, and optionally a time on it.
//
// A month to click in, three days worth a button of their own, and a field
// for whoever would sooner type "fri 3pm". Every choice is applied as it is
// made and the picker stays up: choosing the day and then the time is one
// visit, not two.

(function () {
  const esc = C.esc;

  // Which day a week starts on is the app's answer, so the month here and the
  // week on the grid agree; a browser's guess from its language is the fallback.
  function firstWeekday() {
    const told = C.state.prefs.firstWeekday;
    if (Number.isInteger(told)) return ((told % 7) + 7) % 7;
    try {
      const locale = new Intl.Locale(navigator.language);
      const info = locale.weekInfo || (locale.getWeekInfo && locale.getWeekInfo());
      if (info && info.firstDay) return info.firstDay % 7;
    } catch (_) { /* an old engine */ }
    return 0;
  }
  C.firstWeekday = firstWeekday;

  // A month to press a day in, whose name turns it into the months of a year:
  // another month is two presses away, and not one for each month between.
  // `shown` is what is being looked at, {month, view, fixed}, and is changed in
  // place by `turnMonth`. `mark(ms)` gives a day, or a month, its classes.
  C.showMonth = (ms, view, fixed) => {
    const date = new Date(ms);
    return { month: new Date(date.getFullYear(), date.getMonth(), 1), view: view || 'days', fixed: !!fixed };
  };

  C.monthPage = function (shown, mark) {
    const year = shown.month.getFullYear();
    const index = shown.month.getMonth();
    const months = shown.view === 'months';
    const thisMonth = new Date(C.state.today);
    const name = months ? String(year) : shown.month.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
    const head = `<div class="month-head">`
      + (shown.fixed ? `<b>${esc(name)}</b>`
        : `<button type="button" class="month-name" data-view="${months ? 'days' : 'months'}" title="${months ? 'Back to the days' : 'Another month or year'}"><b>${esc(name)}</b>${C.icon('chevronDown', 11)}</button>`)
      + `<span class="spacer"></span>`
      + `<button type="button" class="icon-btn" data-step="-1" title="${months ? 'The year before' : 'Earlier'}">${C.icon('chevronLeft', 14)}</button>`
      + `<button type="button" class="icon-btn" data-step="1" title="${months ? 'The year after' : 'Later'}">${C.icon('chevronRight', 14)}</button></div>`;

    if (months) {
      let cells = '';
      for (let at = 0; at < 12; at += 1) {
        const date = new Date(year, at, 1);
        const today = year === thisMonth.getFullYear() && at === thisMonth.getMonth();
        cells += `<button type="button" class="a-month${today ? ' today' : ''}${mark(date.getTime())}" data-month="${date.getTime()}" `
          + `aria-label="${esc(date.toLocaleDateString(undefined, { month: 'long', year: 'numeric' }))}">${esc(date.toLocaleDateString(undefined, { month: 'short' }))}</button>`;
      }
      return `${head}<div class="months${shown.fixed ? '' : ' tall'}">${cells}</div>`;
    }

    const first = firstWeekday();
    const lead = (shown.month.getDay() - first + 7) % 7;
    let cells = '';
    for (let cell = 0; cell < 42; cell += 1) {
      const date = new Date(year, index, 1 - lead + cell);
      const ms = date.getTime();
      cells += `<button type="button" class="day${date.getMonth() !== index ? ' out' : ''}${ms === C.state.today ? ' today' : ''}${mark(ms)}" data-day="${ms}">${date.getDate()}</button>`;
    }
    let names = '';
    for (let offset = 0; offset < 7; offset += 1) {
      // 2023-01-01 was a Sunday.
      names += `<span>${esc(new Date(2023, 0, 1 + first + offset).toLocaleDateString(undefined, { weekday: 'narrow' }))}</span>`;
    }
    return `${head}<div class="weekdays">${names}</div><div class="days">${cells}</div>`;
  };

  // Whether a press was on the page's own buttons, which it has then followed.
  C.turnMonth = function (shown, event) {
    const button = event.target.closest('[data-step], [data-view], [data-month]');
    if (!button) return false;
    const { step, view, month } = button.dataset;
    if (step) {
      const by = Number(step) * (shown.view === 'months' ? 12 : 1);
      shown.month = new Date(shown.month.getFullYear(), shown.month.getMonth() + by, 1);
    } else if (view) {
      shown.view = view;
    } else {
      shown.month = new Date(Number(month));
      shown.view = 'days';
    }
    return true;
  };

  // `options`: { title, day, minutes, allowTime, clearLabel, onChange({day, minutes}) }
  // `day` is the start of a day in milliseconds or null; `minutes` is minutes
  // from midnight or null. `month` is where to open when there is no day yet.
  C.openDatePicker = function (at, options) {
    const today = C.state.today;
    const picked = { day: options.day == null ? null : options.day, minutes: options.minutes == null ? null : options.minutes };
    const shown = C.showMonth(picked.day || options.month || today);
    const follow = () => Object.assign(shown, C.showMonth(picked.day));

    C.openPopover(at, (node, close) => {
      node.classList.add('date-picker');

      function apply() {
        options.onChange({ day: picked.day, minutes: picked.minutes });
        draw();
      }

      function draw() {
        const quick = [['Today', today], ['Tomorrow', C.addDays(today, 1)], ['Next Week', C.addDays(today, 7)]];
        const typing = node.querySelector('[name="phrase"]');
        const phrase = typing ? typing.value : '';
        const typingFocused = typing && document.activeElement === typing;
        node.innerHTML = (options.title ? `<div class="form-title">${esc(options.title)}</div>` : '')
          + `<div class="quick">${quick.map(([label, day]) => (
            `<button type="button" class="chip-btn${picked.day === day ? ' on' : ''}" data-day="${day}">${label}</button>`)).join('')}</div>`
          + C.monthPage(shown, (ms) => (shown.view === 'days' && ms === picked.day ? ' on' : ''))
          + (options.allowTime
            ? `<div class="time-row">${C.icon('clock', 14)}`
              + (picked.minutes == null
                ? `<button type="button" class="text-btn" data-do="add-time">Add a time</button>`
                : `<input type="time" name="time" value="${C.timeInputValue(C.atMinutes(today, picked.minutes))}">`
                  + `<span class="spacer"></span><button type="button" class="text-btn" data-do="no-time">Remove</button>`)
              + `</div>`
            : '')
          + `<input type="text" class="phrase" name="phrase" autofocus spellcheck="false" placeholder="${options.allowTime ? 'Or type it: fri 3pm, 12/30, in 3 days' : 'Or type it: fri, 12/30, in 3 days'}">`
          + `<div class="form-buttons">`
          + (picked.day != null ? `<button type="button" class="text-btn" data-do="clear">${esc(options.clearLabel || 'No Date')}</button>` : '')
          + `<span class="spacer"></span><button type="button" class="pill-btn on" data-do="done">Done</button></div>`;
        const field = node.querySelector('[name="phrase"]');
        field.value = phrase;
        if (typingFocused) field.focus();
      }

      async function typed(text) {
        let result = null;
        try { result = await C.call('whenFromText', { text }); } catch (_) { return; }
        if (!result || (result.day == null && (result.minutes == null || !options.allowTime))) {
          return C.toast(`“${text}” is not a day I can read. Try fri, 12/30 or in 3 days.`);
        }
        if (result.day != null) picked.day = result.day;
        if (result.minutes != null && options.allowTime) {
          picked.minutes = result.minutes;
          // A time with no day is for the day already chosen; with none
          // chosen it is the next time that hour comes round.
          if (picked.day == null) {
            picked.day = C.atMinutes(today, result.minutes) > Date.now() ? today : C.addDays(today, 1);
          }
        }
        follow();
        node.querySelector('[name="phrase"]').value = '';
        apply();
      }

      node.addEventListener('click', (event) => {
        const day = event.target.closest('[data-day]');
        if (day) {
          picked.day = Number(day.dataset.day);
          follow();
          return apply();
        }
        if (C.turnMonth(shown, event)) return draw();
        const button = event.target.closest('[data-do]');
        if (!button) return;
        switch (button.dataset.do) {
          case 'add-time':
            if (picked.day == null) picked.day = today;
            // Nine, as anything else that has to invent an hour does.
            picked.minutes = 9 * 60;
            apply();
            { const field = node.querySelector('[name="time"]'); if (field) field.focus(); }
            break;
          case 'no-time': picked.minutes = null; apply(); break;
          case 'clear': picked.day = null; picked.minutes = null; close(); options.onChange({ day: null, minutes: null }); break;
          default: close();
        }
      });

      // The time field reports every digit as it is typed; the block moves
      // when the field is left or Return says it is finished.
      node.addEventListener('change', (event) => {
        if (event.target.name !== 'time' || !event.target.value) return;
        const [hours, minutes] = event.target.value.split(':').map(Number);
        const value = hours * 60 + minutes;
        if (value === picked.minutes) return;
        picked.minutes = value;
        options.onChange({ day: picked.day, minutes: picked.minutes });
      });

      node.addEventListener('keydown', (event) => {
        if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
        event.preventDefault();
        if (event.target.name === 'phrase') {
          const text = event.target.value.trim();
          if (text) typed(text); else close();
        } else if (event.target.name === 'time') {
          event.target.blur();
          close();
        } else {
          close();
        }
      });

      draw();
    });
  };
})();
