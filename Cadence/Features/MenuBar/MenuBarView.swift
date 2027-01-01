import SwiftUI

/// The popover behind the status item: today, the week ahead day by day, or
/// any one list.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(\.openWindow) private var openWindow

    @State private var newTask = ""

    /// Lives on `Preferences` rather than in an `@AppStorage` here: the status
    /// item's count reads it too, and it has to redraw the moment it changes.
    /// Read from there, written through `AppModel` — the Today list is counted
    /// off the same flag, and only the model can restart the queries behind it.
    private var showsOverdue: Bool { preferences.showsOverdue }

    private var now: Date { model.clock }
    private var sections: [AgendaSection] { model.agendaSections(now: now) }

    var body: some View {
        VStack(spacing: 0) {
            runningBar
            header
            Divider()
            agenda
            Divider()
            footer
        }
        // One constant size for every state, never the content's own height.
        // The popover window grows to fit its content but does not shrink back,
        // so any variant shorter than the tallest one — no running timer, a
        // one-line header instead of "Up next" — left the leftover window
        // transparent and the desktop showed through above and below.
        //
        // Everything above and below the agenda therefore has to be fixed, and
        // the agenda absorbs the difference. `.frame` proposes a size rather
        // than enforcing one, so the clip is what actually holds the bound.
        .frame(width: 320, height: 420)
        .clipped()
    }

    private var agenda: some View {
        Group {
            if model.menuBarScope.agendaDays == nil {
                scopedList
            } else if sections.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sections) { section in
                            sectionHeader(section)

                            if section.kind != .overdue || showsOverdue {
                                ForEach(section.items) { item in
                                    AgendaRow(
                                        todo: item.todo,
                                        interval: item.interval,
                                        project: item.project,
                                        now: now,
                                        daysLate: section.kind == .overdue
                                            ? item.daysLate(now) : 0,
                                        undatedLabel: "All day"
                                    )
                                }
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// Overdue is the only section that collapses, and it keeps its count in
    /// the header when closed: a section you can hide has to go on saying how
    /// much is behind it, or hiding it is how the work gets forgotten.
    @ViewBuilder
    private func sectionHeader(_ section: AgendaSection) -> some View {
        if section.kind == .overdue {
            Button {
                model.showsOverdue.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(section.title)
                    Text("\(section.items.count)")
                        .monospacedDigit()
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.orange.opacity(0.18), in: Capsule())
                    Spacer(minLength: 0)
                    Image(systemName: showsOverdue ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showsOverdue
                  ? "Put overdue work away — here, in Today, and in the count"
                  : "Show overdue work again")
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 3)
        } else {
            Text(section.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 3)
        }
    }

    // MARK: - Header

    /// Running timers outrank the agenda: they are the thing costing you
    /// something while the app is off screen.
    @ViewBuilder
    private var runningBar: some View {
        if !model.runningEntries.isEmpty {
            // Scrolls past two timers rather than growing: the window is a
            // fixed height, so anything that grows here comes straight out of
            // the agenda below.
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.runningEntries) { entry in
                        runningRow(entry)
                    }
                    if model.runningEntries.count > 1 {
                        HStack {
                            Spacer()
                            Button("Stop All") { model.stopAllTimers() }
                                .buttonStyle(.quiet)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 108)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
        }
    }

    private func runningRow(_ entry: ProgressEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "stopwatch.fill").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.runningTodo(entry.taskID)?.title ?? "Timing")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text("since \(Format.time(entry.startedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Format.duration(max(1, model.runningSeconds(for: entry.taskID) / 60)))
                .font(.callout.monospacedDigit().weight(.medium))
            Button("Stop") { model.stopTimer(for: entry.taskID) }
                .buttonStyle(.quiet)
        }
    }

    /// The header describes whatever list is below it.
    ///
    /// Pointed at the agenda it is about today: "Now", "Up next", how much is
    /// still open. Pointed at a project or a tag it is about *that*, because
    /// a count sitting directly above a list it does not describe is worse
    /// than no count — switching to a project and reading "3 still open" gave
    /// you today's three and no way to tell.
    ///
    /// The status item's number follows too. Holding it on today was defended
    /// as keeping the badge meaning one thing, which does not survive seeing
    /// the two an inch apart: a badge reading 7 above a list headed "3 open"
    /// is the app contradicting itself, not reporting two facts.
    @ViewBuilder
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            headerFocus
            Spacer(minLength: 8)
            scopeMenu
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// Which list is below, and how to change it.
    private var scopeMenu: some View {
        Menu {
            Button("Today") { model.menuBarScope = .agenda }
            Button(TodoQuery.glanceTitle) { model.menuBarScope = .list(.smart(.upcoming)) }

            if !model.projects.isEmpty {
                Divider()
                ForEach(model.projects) { project in
                    Button(project.name) { model.menuBarScope = .list(.project(project.id)) }
                }
            }

            if !model.tags.isEmpty {
                Divider()
                ForEach(model.tags) { tag in
                    Button("#\(tag.name)") { model.menuBarScope = .list(.tag(tag.id)) }
                }
            }

            // The rest of the sidebar's lists, which cost nothing to offer
            // once a list can be shown here at all.
            Divider()
            ForEach([SmartList.anytime, .stalled], id: \.self) { list in
                Button(list.title) { model.menuBarScope = .list(.smart(list)) }
            }
        } label: {
            Text(model.menuBarScopeTitle)
                .font(.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 104, alignment: .trailing)
        .layoutPriority(1)
        .help("Choose which list the menu bar shows")
    }

    @ViewBuilder
    private var headerFocus: some View {
        Group {
            if case .list = model.menuBarScope {
                scopeSummary
            } else {
                agendaFocus
            }
        }
    }

    /// How much is in the list below, and how much of it is late.
    private var scopeSummary: some View {
        let summary = model.menuBarScopeSummary(now: now)
        return self.summary(
            summary.text,
            symbol: summary.isEmpty
                ? "tray"
                : (summary.late > 0 ? "clock.badge.exclamationmark" : "circle.dashed"),
            tint: summary.isEmpty ? .secondary : (summary.late > 0 ? .orange : .secondary)
        )
    }

    @ViewBuilder
    private var agendaFocus: some View {
        Group {
            switch model.agendaFocus(now: now) {
            case .underway(let item):
                task(item, label: "Now")
            case .next(let item):
                task(item, label: "Up next")
            case .overdue(let count):
                summary(
                    count == 1 ? "1 still open" : "\(count) still open",
                    symbol: "clock.badge.exclamationmark",
                    tint: .orange
                )
            case .allDone(let count):
                summary(
                    count == 1 ? "Done for today" : "All \(count) done",
                    symbol: "checkmark.circle.fill",
                    tint: .green
                )
            case .empty:
                summary("Nothing scheduled", symbol: "calendar", tint: .secondary)
            }
        }
    }

    private func task(_ item: AgendaItem, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(item.todo.title)
                .font(.headline)
                .lineLimit(1)
            if let interval = item.interval {
                Text(remaining(for: interval))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// No trailing `Spacer` and no `maxWidth: .infinity`: the header is an
    /// HStack with the scope switcher on its right, and either of those made
    /// this greedy enough to push the switcher out past the window's clip —
    /// where it was not merely cramped, it was invisible.
    private func summary(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).lineLimit(1)
        }
    }

    private func remaining(for interval: DateInterval) -> String {
        if interval.contains(now) {
            let left = Int(interval.end.timeIntervalSince(now) / 60)
            return "\(Format.time(interval.start))–\(Format.time(interval.end)) · "
                + "\(Format.duration(max(1, left))) left"
        }
        let until = Int(interval.start.timeIntervalSince(now) / 60)
        return "\(Format.time(interval.start)) · in \(Format.duration(max(1, until)))"
    }

    /// A project or tag, flat and in date order.
    ///
    /// No day headers, unlike Today and the week. Those are a schedule, where
    /// "Tomorrow" is the thing you are reading for; a project is a body of
    /// work where most tasks have no date at all, and bucketing it would be
    /// six headers over nine rows in a 320pt window.
    @ViewBuilder
    private var scopedList: some View {
        let rows = model.menuBarScopedRows()
        if rows.isEmpty {
            emptyScope
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { detail in
                        AgendaRow(
                            todo: detail.todo,
                            interval: detail.blocks.first.map {
                                DateInterval(start: $0.startAt, end: $0.endAt)
                            },
                            // Hidden inside its own project: a column of the
                            // same dot and the same word down every row is
                            // furniture, not information.
                            project: showsProjectOnRows ? detail.project : nil,
                            now: now,
                            daysLate: daysLate(detail),
                            undatedLabel: undatedLabel(detail)
                        )
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }

    private var showsProjectOnRows: Bool {
        if case .list(.project) = model.menuBarScope { return false }
        return true
    }

    private func daysLate(_ detail: TodoDetail) -> Int {
        guard let due = detail.menuBarSortDate else { return 0 }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: due)
        let today = calendar.startOfDay(for: now)
        guard day < today else { return 0 }
        return calendar.dateComponents([.day], from: day, to: today).day ?? 0
    }

    /// The date line for a task with no block. Nil when it has no date either
    /// — an empty slot reads better than the word "Someday".
    private func undatedLabel(_ detail: TodoDetail) -> String? {
        detail.todo.dueAt.map(Format.date)
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Image(systemName: "calendar")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(model.menuBarScope == .agenda
                 ? "Nothing left today"
                 : "Nothing in the next \(TodoQuery.glanceDays) days")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }

    private var emptyScope: some View {
        VStack(spacing: 4) {
            Image(systemName: "tray")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text("Nothing in \(model.menuBarScopeTitle)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle").foregroundStyle(.secondary)
                TextField("Add a task", text: $newTask)
                    .textFieldStyle(.plain)
                    .onSubmit(add)
            }

            HStack {
                Button("Open Cadence") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                Button("Report") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "report")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func add() {
        let parsed = CaptureParser.parse(newTask)
        guard !parsed.isEmpty else { return }
        model.createTodo(
            title: parsed.title,
            tagNames: parsed.tagNames,
            priority: parsed.priority,
            estimateMinutes: parsed.estimateMinutes,
            dueAt: parsed.dueAt,
            scheduledAt: parsed.scheduledAt,
            repeats: parsed.repeats,
            context: model.menuBarCaptureContext
        )
        newTask = ""
    }
}

// MARK: - Row

private struct AgendaRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var todo: Todo
    /// The block this sits in, when it has one.
    var interval: DateInterval?
    var project: Project?
    var now: Date
    /// 0 unless this is listed under Overdue and belongs to an earlier day.
    var daysLate: Int = 0
    /// What the time slot says when there is no block. "All day" in the
    /// agenda, where everything has a day by definition; a due date, or
    /// nothing at all, in a project where most work has neither.
    var undatedLabel: String?

    @State private var isHovering = false

    private var isTiming: Bool { model.isTiming(todo.id) }
    private var hasPassed: Bool { interval.map { $0.end <= now } ?? false }
    private var isUnderway: Bool { interval.map { $0.contains(now) } ?? false }

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { todo.isCompleted },
                set: { _ in model.toggleCompleted(todo.id) }
            )) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                Text(todo.title)
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(hasPassed ? .secondary : .primary)

                HStack(spacing: 5) {
                    // Leads the line: a carried-over block otherwise shows a
                    // bare "10:00–10:30" that reads exactly like today's.
                    if daysLate > 0 {
                        Text(daysLate == 1 ? "1 day late" : "\(daysLate) days late")
                            .fontWeight(.medium)
                            .foregroundStyle(.orange)
                    }
                    if let interval {
                        Text("\(Format.time(interval.start))–\(Format.time(interval.end))")
                            .monospacedDigit()
                    } else if let undatedLabel {
                        Text(undatedLabel)
                    }
                    if let project {
                        Dot(colorHex: project.colorHex, size: 5)
                        Text(project.name).lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            // Timing from here, without opening the app — the menu bar is
            // where you are when you actually start work.
            if isTiming {
                Text(Format.duration(max(1, model.runningSeconds(for: todo.id) / 60)))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.tint)
            } else if isUnderway {
                Text("now")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.tint.opacity(0.2), in: Capsule())
            }

            if isTiming || isHovering {
                Button {
                    model.toggleTimer(for: todo.id)
                } label: {
                    Image(systemName: isTiming ? "stop.circle.fill" : "play.circle")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(isTiming ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .help(isTiming ? "Stop the timer" : "Start timing this task")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(isHovering ? Color.primary.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture {
            // Opening the detail is more useful than opening the window on a
            // list you are only glancing at.
            model.inspect(todo.id)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
