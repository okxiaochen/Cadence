import Foundation
#if canImport(AppKit)
import AppKit
#endif
import Observation

/// How the window is laid out: the list, the calendar, or both.
///
/// It is the page's to draw and the View menu's to change, so it lives in
/// preferences where both can reach it.
enum WorkspaceMode: String, CaseIterable, Identifiable, Hashable {
    case list, calendar, split

    var id: String { rawValue }
}

/// Where the window's arrangement is kept.
///
/// **No dots in these.** Two of them are read through `@AppStorage` in the
/// `App`, which watches its key with KVO — and to KVO a dot makes it a key
/// *path*. It then cannot tell its own key from any other, treats every
/// write to defaults as a change, and re-evaluates the scenes; the menu
/// bar item's own write-back answers each of those with another write, and
/// the app sits at 85% CPU with none of our code on the stack.
///
/// The names say "webInterface" because for one version there were two
/// interfaces and each kept its own. They are left as they are: a key is
/// where somebody's window is remembered, and renaming it forgets it.
enum WebInterface {
    enum Key {
        static let layout = "webInterfaceLayout"
        static let showsSidebar = "webInterfaceShowsSidebar"
        static let sizes = "webInterfaceSizes"
        static let scale = "webInterfaceScale"
        static let hours = "webInterfaceHours"
    }
}

extension Notification.Name {
    /// ⌘N, from the menu bar: put the caret in the list's "new task" field.
    static let focusComposer = Notification.Name("dev.xiaochen.Cadence.focusComposer")
    /// A menu command the page answers in its own way. The object is the
    /// command's name: the menu bar says what was asked for, and the page —
    /// which knows what is selected, focused and open — decides what that is.
    static let webCommand = Notification.Name("dev.xiaochen.Cadence.webCommand")
    /// The other way about: the page asks for a window it cannot open. The
    /// object is the window's name.
    static let openFromPage = Notification.Name("dev.xiaochen.Cadence.openFromPage")
}

/// Everything the page knows and everything it can do.
///
/// One snapshot of state out, named actions in. The page holds no copy of the
/// rules: it draws what `state()` says and asks `perform` for changes, which
/// go through `AppModel` exactly as a click in the SwiftUI interface would —
/// so the invariants, and undo, are the same ones.
///
/// The whole state is sent on every change rather than a diff. It is a few
/// hundred rows at most, the page morphs its DOM against it, and a diff
/// protocol would be a second description of the model that could be wrong.
@MainActor
final class WebBridge {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    let model: AppModel
    let preferences: Preferences

    /// Bumped on every refresh. The browser transport polls it; the drag code
    /// uses it to know when the state it is waiting for has arrived.
    ///
    /// Counted on from the time of day rather than from nothing, so that a
    /// page left open while this was replaced — by a restart, or on a server by
    /// making room for another device — holds a number that is behind it.
    private(set) var version = Int(Date().timeIntervalSince1970 * 1000)
    private(set) var stateJSON = "{}"

    /// Called after `stateJSON` has been rebuilt: the window's turn, then
    /// the server's, which has requests waiting on exactly this.
    var onChange: (() -> Void)?
    var onServe: (() -> Void)?

    private let defaults = UserDefaults.forCadence
    private var defaultsObserver: (any NSObjectProtocol)?
    private var systemObservers: [any NSObjectProtocol] = []
    private var lastUI: [String: AnyHashable] = [:]

    /// Whether one device has this to itself (`WebSharing.bridge(for:)`), and
    /// so may arrange it to suit its own screen.
    let isOneDevices: Bool

    init(model: AppModel, preferences: Preferences, isOneDevices: Bool = false) {
        self.isOneDevices = isOneDevices
        self.model = model
        self.preferences = preferences
        if !isOneDevices {
            if let scale = defaults.string(forKey: WebInterface.Key.scale).flatMap(CalendarScale.init(rawValue:)) {
                model.calendarScale = scale
            }
            model.onScaleChange = { [defaults] in defaults.set($0.rawValue, forKey: WebInterface.Key.scale) }
        }
        refresh()

        // The View menu writes layout and sidebar straight to defaults, which
        // observation tracking cannot see.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.uiSignature() != self.lastUI else { return }
                self.refresh()
            }
        }

        #if canImport(AppKit)
        // The accent colour and the 12- or 24-hour clock are the system's
        // settings, and neither is anything observation tracking can see.
        systemObservers = [NSColor.systemColorsDidChangeNotification, NSLocale.currentLocaleDidChangeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            }
        }
        #endif
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        systemObservers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - State out

    /// Rebuilds the snapshot and re-arms tracking on everything it read.
    ///
    /// `onChange` of `withObservationTracking` fires once, before the change
    /// lands, so the rebuild is deferred a turn — which also folds a burst of
    /// property writes into one snapshot.
    private func refresh() {
        var built: [String: Any] = [:]
        withObservationTracking {
            built = state()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleRefresh() }
        }
        version += 1
        built["version"] = version
        lastUI = uiSignature()
        if let data = try? JSONSerialization.data(withJSONObject: built),
           let text = String(data: data, encoding: .utf8) {
            stateJSON = text
        }
        onChange?()
        onServe?()
    }

    /// One write to the database comes back as several changes — the list,
    /// the blocks, the sidebar's counts, each from an observation of its own,
    /// a few milliseconds apart. Eight snapshots were being built and drawn
    /// for one dropped block, some of them showing a block the list had not
    /// heard about yet. Waiting a frame folds them into one.
    /// Said outright as well as listened for: Foundation on Linux sends no
    /// notification when a default changes.
    private func arrangementChanged() {
        if uiSignature() != lastUI { refresh() }
    }

    private var refreshPending = false
    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPending = false
                self?.refresh()
            }
        }
    }

    private func uiSignature() -> [String: AnyHashable] {
        [
            "layout": layout,
            "sidebar": showsSidebar,
            "hours": defaults.bool(forKey: WebInterface.Key.hours),
            // The page owns these and ignores them after its first look, but
            // a page loaded later has to be handed the ones it left.
            "sizes": (defaults.dictionary(forKey: WebInterface.Key.sizes) ?? [:]) as NSDictionary,
        ]
    }

    private var layout: String {
        let stored = defaults.string(forKey: WebInterface.Key.layout) ?? ""
        return WorkspaceMode(rawValue: stored)?.rawValue ?? WorkspaceMode.split.rawValue
    }

    private var showsSidebar: Bool {
        defaults.object(forKey: WebInterface.Key.showsSidebar) as? Bool ?? true
    }

    func state() -> [String: Any] {
        let now = model.clock
        let calendar = Calendar.current

        var out: [String: Any] = [
            "now": ms(Date()),
            "today": ms(calendar.startOfDay(for: Date())),
            "own": isOneDevices,
            "ui": [
                "layout": layout,
                "sidebar": showsSidebar,
                "hours": defaults.bool(forKey: WebInterface.Key.hours),
                "sizes": defaults.dictionary(forKey: WebInterface.Key.sizes) ?? [:],
            ] as [String: Any],
            "prefs": [
                "snapMinutes": preferences.snapMinutes,
                "hourHeight": preferences.hourHeight,
                "defaultEstimate": preferences.defaultEstimateMinutes,
                "showsOverdue": model.showsOverdue,
                "accent": Self.accentHex,
                "hour12": Self.uses12HourClock,
                // 0 for Sunday. The month in the date picker starts its weeks
                // where the grid beside it does.
                "firstWeekday": Region.firstWeekday - 1,
                // The window behind the page is a blur of the desktop; the
                // page stops painting its own fills over it.
                "translucent": preferences.background.isTranslucent,
            ] as [String: Any],
            "query": query(),
            "sidebar": sidebar(),
            "sections": model.sections.map { section in
                var item: [String: Any] = [
                    "id": section.id,
                    "title": section.title,
                    "quickAdd": section.acceptsQuickAdd,
                    "items": section.items.map { detail in
                        var row = task(detail, now: now)
                        if section.id == WeekReview.SectionID.stalled {
                            row["quiet"] = Self.quiet(since: WeekReview.quietSince(detail), now: now)
                        } else if section.id == WeekReview.SectionID.done, let finished = detail.todo.completedAt {
                            row["finished"] = ms(finished)
                        }
                        return row
                    },
                ]
                if let color = section.colorHex { item["color"] = color }
                if let symbol = section.symbolName { item["symbol"] = symbol }
                if let date = section.date { item["date"] = ms(date) }
                return item
            },
            "calendar": calendarState(now: now),
            "selection": Array(model.selection),
            "timing": model.runningEntries.map(\.taskID),
        ]
        if let id = model.selectedBlockID { out["selectedBlock"] = id }
        if let detail = model.inspectedDetail { out["detail"] = detailState(detail, now: now) }
        if model.query.selection == .smart(.review) { out["review"] = review(now: now) }
        return out
    }

    /// The week in numbers: what was finished and how long was recorded, for
    /// each project and altogether. Time on something that is not finished is
    /// time all the same, so a project can be here with nothing done.
    private func review(now: Date) -> [String: Any] {
        let start = WeekReview.start(now: now, calendar: .current)
        let report = model.timeReport(in: DateInterval(start: start, end: max(start, now)))
        let done = model.sections.first { $0.id == WeekReview.SectionID.done }?.items ?? []
        var order: [String] = []
        var found: [String: (project: Project?, done: Int, minutes: Int)] = [:]
        func add(_ project: Project?, done: Int, minutes: Int) {
            let key = project?.id ?? ""
            if found[key] == nil { order.append(key) }
            found[key, default: (project, 0, 0)].done += done
            found[key]?.minutes += minutes
        }
        for item in done { add(item.project, done: 1, minutes: 0) }
        for entry in report.byProject() where entry.minutes > 0 { add(entry.project, done: 0, minutes: entry.minutes) }
        return [
            "minutes": report.totalMinutes,
            // Nowhere goes last, as it does in the list under it.
            "projects": (order.filter { !$0.isEmpty } + order.filter(\.isEmpty)).compactMap { key in
                found[key].map { item -> [String: Any] in
                    var out: [String: Any] = ["name": item.project?.name ?? "No project", "done": item.done, "minutes": item.minutes]
                    if let project = item.project { out["color"] = project.colorHex }
                    return out
                }
            },
        ]
    }

    private static func quiet(since: Date, now: Date) -> String {
        let days = Int(now.timeIntervalSince(since) / 86_400)
        return days < 60 ? "\(days / 7) weeks" : "\(days / 30) months"
    }

    /// The colour the user picked in System Settings, which every native
    /// control takes. A page that kept a blue of its own would be the one
    /// thing in the window that had not heard.
    private static var accentHex: String {
        #if canImport(AppKit)
        guard let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return "#0A7AFF" }
        return String(
            format: "#%02X%02X%02X",
            Int((color.redComponent * 255).rounded()),
            Int((color.greenComponent * 255).rounded()),
            Int((color.blueComponent * 255).rounded())
        )
        #else
        return ServerPerson.accent ?? "#0A7AFF"
        #endif
    }

    /// Asked of the formatter rather than of the locale: the "24-Hour Time"
    /// switch overrides what the region would otherwise use.
    private static var uses12HourClock: Bool {
        DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: Region.locale)?.contains("a") ?? true
    }

    private func query() -> [String: Any] {
        let query = model.query
        var title = "Tasks"
        var tint = ""
        switch query.selection {
        case .smart(let list):
            title = list.title
            tint = list.colorHex
        case .project(let id):
            let project = model.projects.first { $0.id == id }
            title = project?.name ?? "Project"
            tint = project?.colorHex ?? ""
        case .tag(let id):
            let tag = model.tags.first { $0.id == id }
            title = tag.map { "#\($0.name)" } ?? "Tag"
            tint = tag?.colorHex ?? ""
        }

        var chips: [String] = []
        if let id = model.currentProjectID, let project = model.projects.first(where: { $0.id == id }) {
            chips.append("@\(project.name)")
        }
        chips.append(contentsOf: model.currentTagNames.map { "#\($0)" })
        if let date = model.currentDefaultDate { chips.append(Format.relativeDue(date)) }

        return [
            "selection": query.selection.storageKey,
            "title": title,
            "tint": tint,
            "grouping": query.grouping.rawValue,
            "resolvedGrouping": query.resolvedGrouping.rawValue,
            "sort": query.sort.rawValue,
            "showsCompleted": query.showsCompleted,
            "canHoldOverdue": query.canHoldOverdue,
            "isEmpty": model.isEmpty,
            "chips": chips,
            "groupings": TodoGrouping.allCases.map { ["id": $0.rawValue, "title": $0.title] },
            "sorts": TodoSort.allCases.map { ["id": $0.rawValue, "title": $0.title] },
        ]
    }

    private func sidebar() -> [String: Any] {
        [
            "smart": SmartList.allCases.map { list in
                [
                    "key": SidebarSelection.smart(list).storageKey,
                    "id": list.rawValue,
                    "title": list.title,
                    "color": list.colorHex,
                    "count": model.smartCounts[list] ?? 0,
                ] as [String: Any]
            },
            "projects": model.projects.map { project in
                [
                    "key": SidebarSelection.project(project.id).storageKey,
                    "id": project.id,
                    "name": project.name,
                    "color": project.colorHex,
                    "count": model.projectCounts[project.id] ?? 0,
                ] as [String: Any]
            },
            "tags": model.tags.map { tag in
                [
                    "key": SidebarSelection.tag(tag.id).storageKey,
                    "id": tag.id,
                    "name": tag.name,
                    "color": tag.colorHex,
                    "count": model.tagCounts[tag.id] ?? 0,
                ] as [String: Any]
            },
            "palette": Palette.choices,
        ]
    }

    private func task(_ detail: TodoDetail, now: Date) -> [String: Any] {
        let todo = detail.todo
        var out: [String: Any] = [
            "id": todo.id,
            "title": todo.title,
            "status": todo.status.rawValue,
            "done": todo.isCompleted,
            "closed": todo.status.isTerminal,
            "priority": todo.priority.rawValue,
            "tags": detail.tags.map { ["id": $0.id, "name": $0.name, "color": $0.colorHex] },
            "children": detail.children.map { task($0, now: now) },
            "tracked": detail.progress.trackedSeconds(now: now),
            "running": model.isTiming(todo.id),
        ]
        if let estimate = todo.estimateMinutes { out["estimate"] = estimate }
        if let rule = todo.repeats { out["repeat"] = rule.title }
        if let parent = todo.parentID { out["parentID"] = parent }
        if let parent = detail.parentTitle { out["parent"] = parent }
        if let project = detail.project {
            out["project"] = ["id": project.id, "name": project.name, "color": project.colorHex]
        }
        if let due = todo.dueAt {
            let label = Format.due(due, now: now)
            out["dueAt"] = ms(due)
            out["due"] = ["text": label.text, "tone": tone(label.tone)]
        }
        if let block = detail.blocks.first {
            out["block"] = ["id": block.id, "start": ms(block.startAt), "end": ms(block.endAt)]
        }
        if let preview = detail.notesPreview { out["notesPreview"] = preview }
        if let last = detail.progress.lastAt, !detail.progress.isRunning,
           !Calendar.current.isDateInToday(last) {
            out["lastProgress"] = Format.daysAgo(last, now: now)
        }
        return out
    }

    private func tone(_ tone: Format.DueTone) -> String {
        switch tone {
        case .neutral: "neutral"
        case .late: "late"
        case .stale: "stale"
        }
    }

    private func calendarState(now: Date) -> [String: Any] {
        let days = model.visibleDays
        var entries: [[String: Any]] = []
        for positioned in model.positionedEntries {
            var item: [String: Any] = [
                "start": ms(positioned.entry.interval.start),
                "end": ms(positioned.entry.interval.end),
                "day": positioned.dayIndex,
                "column": positioned.column,
                "columns": positioned.columnCount,
                "span": positioned.span,
            ]
            switch positioned.entry.kind {
            case .planned(let block):
                item["kind"] = "block"
                item["id"] = block.id
                item["taskID"] = block.todo.id
                item["title"] = block.todo.title
                item["color"] = block.colorHex
                item["done"] = block.todo.isCompleted
                // Touching is not overlapping: a block that ends as the next
                // begins is a full morning, not a clash.
                let interval = positioned.entry.interval
                item["conflicts"] = model.conflictIntervals(excluding: block.id).contains { $0.overlaps(interval) }
            case .tracked(let session):
                item["kind"] = "session"
                item["id"] = session.id
                item["taskID"] = session.todo.id
                item["title"] = session.todo.title
                item["color"] = session.colorHex
                item["running"] = session.entry.isRunning
                item["note"] = session.entry.note
                item["seconds"] = session.entry.seconds(now: now)
            }
            entries.append(item)
        }

        let allDay: [[String: Any]] = days.map { day in
            [
                "events": model.allDayEvents(on: day).map {
                    [
                        "id": $0.id, "title": $0.title, "color": $0.colorHex,
                        "start": ms($0.start), "end": ms($0.end), "calendar": $0.calendarTitle,
                    ] as [String: Any]
                },
                "tasks": model.dueTasks(on: day).map {
                    [
                        "id": $0.id,
                        "title": $0.todo.title,
                        "done": $0.todo.isCompleted,
                        "color": $0.project?.colorHex ?? Palette.unassignedBlockColor,
                    ] as [String: Any]
                },
            ]
        }

        let busy: [[String: Any]] = days.enumerated().flatMap { index, day in
            model.busyEvents(on: day).map { event in
                [
                    "id": event.id,
                    "title": event.title,
                    "start": ms(event.start),
                    "end": ms(event.interval.end),
                    // What is drawn stops after two days; this is when it does.
                    "ends": ms(event.end),
                    "calendar": event.calendarTitle,
                    "day": index,
                    "color": event.colorHex,
                ] as [String: Any]
            }
        }

        let access: String
        switch model.eventKit.access {
        case .unknown: access = "unknown"
        // On a server there is no permission to give, and telling an iPad to
        // look in System Settings sends somebody to look for one.
        case .denied: access = isOneDevices ? "none" : "denied"
        case .authorized: access = "authorized"
        }

        let isMonth = model.calendarScale == .month
        return [
            "scale": model.calendarScale.rawValue,
            "month": isMonth ? ms(CalendarScale.month(of: model.calendarAnchor)) : NSNull(),
            "scales": CalendarScale.allCases.map { ["id": $0.rawValue, "title": $0.title] },
            "days": days.map(ms),
            "title": isMonth ? CalendarRange.title(forMonthOf: model.calendarAnchor) : CalendarRange.title(for: days),
            "entries": entries,
            "allDay": allDay,
            "busy": busy,
            "access": access,
            "openingHour": CalendarLayout.openingHour(
                startingAt: model.scheduledBlocks.filter { !$0.block.isAllDay }.map(\.block.startAt)
            ),
        ]
    }

    private func detailState(_ detail: TodoDetail, now: Date) -> [String: Any] {
        var out = task(detail, now: now)
        out["notes"] = detail.todo.notes
        if let deferAt = detail.todo.deferAt { out["deferAt"] = ms(deferAt) }
        if let parent = detail.todo.parentID {
            out["parentID"] = parent
        } else {
            out["repeating"] = repeating(detail.todo, now: now)
        }
        out["entries"] = model.inspectedEntries.map { entry in
            var item: [String: Any] = [
                "id": entry.id,
                "kind": entry.kind.rawValue,
                "note": entry.note,
                "start": ms(entry.startedAt),
                "running": entry.isRunning,
                "seconds": entry.seconds(now: now),
            ]
            if let end = entry.endedAt { item["end"] = ms(end) }
            return item
        }
        if let calibration = model.calibration(for: detail.todo) {
            var line = "Similar tasks took \(Format.duration(calibration.medianMinutes))"
                + " (median of \(calibration.count))"
            if let ratio = calibration.estimateRatio, ratio >= 1.25 || ratio <= 0.8 {
                line += ratio > 1
                    ? ", about \(String(format: "%.1f", ratio))× their estimate"
                    : ", under their estimate"
            }
            out["calibration"] = line
            out["calibrationBasis"] = "From \(calibration.count) finished tasks with \(calibration.basis.title)"
        }
        return out
    }

    /// What the repeat menu offers: the usual ones in words, for the day this
    /// task is on, and the parts of its own rule to begin a change from.
    private func repeating(_ todo: Todo, now: Date) -> [String: Any] {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: todo.dueAt ?? now)
        let current = todo.repeats
        var often = current
        often?.until = nil
        let usual = [
            RepeatRule(unit: .day), RepeatRule(unit: .week, weekdays: [2, 3, 4, 5, 6]), RepeatRule(unit: .week),
            RepeatRule(unit: .week, every: 2), RepeatRule(unit: .month), RepeatRule(unit: .year)
        ].map { $0.resolved(for: day, calendar: calendar) }
        let start = current ?? RepeatRule(unit: .week)
        var out: [String: Any] = [
            "choices": usual.map { ["label": $0.title, "on": $0 == often] as [String: Any] },
            "unit": start.unit.rawValue,
            "every": start.every,
            "weekdays": (start.weekdays.isEmpty ? [calendar.component(.weekday, from: day)] : start.weekdays.sorted()),
            "day": start.day ?? calendar.component(.day, from: day),
            "month": start.month ?? calendar.component(.month, from: day),
        ]
        out["isUsual"] = often.map(usual.contains) ?? true
        if let often { out["often"] = often.title }
        if let until = current?.until, let last = RepeatRule.day(until, calendar: calendar) { out["until"] = ms(last) }
        return out
    }

    private func ms(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded()
    }

    // MARK: - Actions in

    /// The one way the page changes anything.
    ///
    /// Returns a JSON-encodable value, or throws a `Failure` whose message is
    /// shown to the user as it stands.
    func perform(_ action: String, _ args: [String: Any]) throws -> Any {
        let a = Arguments(args)

        switch action {
        // Reading
        case "state":
            return ["version": version]

        case "search":
            return try search(try a.string("text"))

        case "eventDetails":
            guard let more = model.eventKit.details(id: try a.string("id"), start: try a.date("start")) else { return [:] as [String: Any] }
            return ["location": more.location, "url": more.url, "notes": more.notes, "people": more.people]

        // Which list, and how it is arranged
        case "setSelection":
            guard let selection = SidebarSelection(storageKey: try a.string("key")) else {
                throw Failure(message: "No such list.")
            }
            model.query.selection = selection
        case "setGrouping":
            guard let value = TodoGrouping(rawValue: try a.string("value")) else { throw badValue() }
            model.query.grouping = value
        case "setSort":
            guard let value = TodoSort(rawValue: try a.string("value")) else { throw badValue() }
            model.query.sort = value
        case "setShowsCompleted":
            model.query.showsCompleted = try a.bool("value")
        case "setShowsOverdue":
            model.showsOverdue = try a.bool("value")

        // Tasks
        case "parseCapture":
            let parsed = CaptureParser.parse(try a.string("text"))
            return ["chips": parsed.summaryChips, "isEmpty": parsed.isEmpty]
        case "whenFromText":
            // The capture grammar already reads "fri 3pm"; a second date
            // parser in the page would be one more thing to disagree with it.
            //
            // The day and the time of day come back apart, because which of
            // them was typed decides what is kept: "fri" on a task at 3 pm is
            // Friday at 3, and "4pm" on Friday's task is still Friday.
            let calendar = Calendar.current
            let parsed = DatePhraseParser.parse(try a.string("text"), now: Date(), calendar: calendar)
            guard parsed.remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSNull() }
            var out: [String: Any] = [:]
            if let date = parsed.date { out["day"] = ms(calendar.startOfDay(for: date)) }
            if let time = parsed.timeOfDay { out["minutes"] = time.minutesFromMidnight }
            return out.isEmpty ? NSNull() : out
        case "createTask":
            let parsed = CaptureParser.parse(try a.string("text"))
            guard !parsed.isEmpty else { return NSNull() }
            // A day section files under its own day unless the text names one.
            let sectionDay = a.optionalDate("day")
            var scheduledAt = parsed.scheduledAt
            if let typed = scheduledAt, let sectionDay, parsed.timeOnly || parsed.dateIsImplied {
                let day = parsed.repeats?.first(onOrAfter: sectionDay, calendar: .current) ?? sectionDay
                let time = Calendar.current.dateComponents([.hour, .minute], from: typed)
                scheduledAt = Calendar.current.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? typed
            }
            var typed = scheduledAt ?? parsed.dueAt
            if let rule = parsed.repeats, parsed.dateIsImplied, parsed.scheduledAt == nil, let sectionDay {
                typed = rule.first(onOrAfter: sectionDay, calendar: .current)
            }
            let id = model.createTodo(
                title: parsed.title,
                projectID: projectID(named: parsed.projectName),
                tagNames: parsed.tagNames,
                priority: parsed.priority,
                estimateMinutes: parsed.estimateMinutes,
                dueAt: sectionDay == nil ? parsed.dueAt : (typed ?? sectionDay),
                scheduledAt: scheduledAt,
                repeats: parsed.repeats,
                // Typed on the calendar with no list beside it: the list that
                // is out of sight has no say in where it goes.
                context: a.optionalBool("alone") == true ? CaptureContext(projectID: nil, tagNames: [], dueAt: nil) : nil
            )
            return ["id": id ?? ""]
        case "toggleDone":
            model.toggleCompleted(try a.string("id"))
        case "setStatus":
            guard let status = TodoStatus(rawValue: try a.string("status")) else { throw badValue() }
            model.setStatus(status, for: try a.strings("ids"))
        case "keep":
            model.keep(ids: try a.strings("ids"))
        case "delete":
            model.delete(ids: try a.strings("ids"))
        case "rename":
            let title = try a.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, var todo = try todo(a.string("id")), todo.title != title else { break }
            todo.title = title
            model.update(todo, actionName: "Rename Task")
        case "setNotes":
            guard var todo = try todo(a.string("id")) else { break }
            let notes = try a.string("notes")
            guard todo.notes != notes else { break }
            todo.notes = notes
            model.update(todo, actionName: "Edit Notes")
        case "setPriority":
            guard let priority = Priority(rawValue: try a.int("priority")) else { throw badValue() }
            model.setPriority(priority, for: try a.strings("ids"))
        case "setProject":
            model.setProject(a.optionalString("project"), for: try a.strings("ids"))
        case "toggleTag":
            model.toggleTag(try a.string("tag"), for: try a.strings("ids"))
        case "addTagNamed":
            model.addTag(named: try a.string("name"), to: try a.strings("ids"))
        case "setEstimate":
            model.setEstimate(a.optionalInt("minutes"), for: try a.strings("ids"))
        case "setEstimateText":
            let text = try a.string("text").trimmingCharacters(in: .whitespaces)
            // "2h 30m" is how a length is written; the capture grammar reads
            // a single token, so the space comes out first.
            let minutes = text.isEmpty ? nil : CaptureParser.minutes(from: text.filter { !$0.isWhitespace })
            if !text.isEmpty, minutes == nil {
                throw Failure(message: "“\(text)” is not a length of time. Try 45m or 1h 30m.")
            }
            model.setEstimate(minutes, for: try a.strings("ids"))
        case "setWhen":
            model.setWhen(a.optionalDate("date"), includesTime: a.optionalBool("time") ?? false, for: try a.strings("ids"))
        case "setDefer":
            guard var todo = try todo(a.string("id")) else { break }
            todo.deferAt = a.optionalDate("date")
            model.update(todo, actionName: "Change Defer Date")
        case "setRepeat":
            let text = a.optionalString("rule")
            let rule = text.flatMap { RepeatRule(phrase: $0) }
            if let text, rule == nil {
                throw Failure(message: "“\(text)” is not something I can repeat. Try every 2 weeks on Monday.")
            }
            model.setRepeat(rule, for: try a.string("id"))
        case "addSubtask":
            let id = model.addSubtask(to: try a.string("id"), title: a.optionalString("title") ?? "")
            return ["id": id ?? ""]
        case "toggleTimer":
            model.toggleTimer(for: try a.string("id"))
        case "stopTimer":
            model.stopTimer(for: try a.string("id"), note: a.optionalString("note") ?? "")
        case "logProgress":
            model.logProgress(try a.string("text"), for: try a.string("id"))
        case "saveProgress":
            // One action for the editor's three outcomes: a correction to an
            // entry, time that was spent with no timer running, or a note
            // filed at a time other than now.
            let taskID = try a.string("id")
            let start = try a.date("start")
            let note = (a.optionalString("note") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let entryID = a.optionalString("entry") {
                guard var entry = model.inspectedEntries.first(where: { $0.id == entryID }) else {
                    throw Failure(message: "That entry is no longer there.")
                }
                if entry.isRunning {
                    guard start <= Date() else { throw Failure(message: "A running timer cannot have started in the future.") }
                } else if entry.kind == .session {
                    guard let end = a.optionalDate("end"), end > start else {
                        throw Failure(message: "The time has to end after it starts.")
                    }
                    entry.endedAt = end
                }
                entry.startedAt = start
                entry.note = note
                model.updateProgress(entry)
            } else if (a.optionalString("kind") ?? "session") == "session" {
                guard let end = a.optionalDate("end"), end > start else {
                    throw Failure(message: "The time has to end after it starts.")
                }
                model.logSession(from: start, to: end, note: note, for: taskID)
            } else {
                guard !note.isEmpty else { throw Failure(message: "A note needs something written in it.") }
                model.logProgress(note, at: start, for: taskID)
            }
        case "deleteProgress":
            let id = try a.string("entry")
            // From the detail panel's list, or from the calendar, where the
            // session on the grid may belong to a task nobody has open.
            guard let entry = model.inspectedEntries.first(where: { $0.id == id })
                ?? model.trackedSessions.first(where: { $0.id == id })?.entry else { break }
            model.deleteProgress(entry)

        // Where a task sits
        case "moveToDay":
            model.moveToDay(try a.date("day"), for: try a.strings("ids"))
        case "reorder":
            model.reorder(
                try a.strings("ids"),
                relativeTo: try a.string("target"),
                placeAfter: try a.bool("after"),
                day: a.optionalDate("day")
            )
        case "dropOnList":
            guard let selection = SidebarSelection(storageKey: try a.string("key")) else { throw badValue() }
            model.applyDrop(selection, to: try a.strings("ids"))

        // The calendar
        case "schedule":
            // Several tasks dropped together go down one after another from
            // where the first landed. They are one undo step without being
            // told to be: everything registered before the event ends is.
            let ids = try a.optionalStrings("ids") ?? [a.string("id")]
            var start = try a.date("start")
            var blocks: [String] = []
            for id in ids {
                guard let blockID = model.schedule(
                    todoID: id,
                    at: start,
                    duration: ids.count == 1 ? a.optionalInt("minutes") : nil
                ) else { continue }
                blocks.append(blockID)
                if let block = model.block(withID: blockID) { start = block.endAt }
            }
            return ["block": blocks.first ?? "", "blocks": blocks]
        case "setBlockInterval":
            let start = try a.date("start")
            let end = try a.date("end")
            guard end > start else { throw Failure(message: "A block has to end after it starts.") }
            model.setBlockInterval(
                try a.string("id"),
                to: DateInterval(start: start, end: end),
                actionName: (a.optionalString("kind") ?? "move") == "move" ? "Move Block" : "Resize Block"
            )
        case "setBlockDuration":
            model.setBlockDuration(try a.string("id"), minutes: try a.int("minutes"))
        case "deleteBlock":
            model.deleteBlock(try a.string("id"))
        case "selectBlock":
            model.selectedBlockID = a.optionalString("id")
        case "calendar":
            if let scale = a.optionalString("scale").flatMap(CalendarScale.init(rawValue:)) {
                model.calendarScale = scale
            }
            if let step = a.optionalInt("step") { model.stepCalendar(by: step) }
            if a.optionalBool("today") == true { model.goToToday() }
            if let anchor = a.optionalDate("anchor") { model.calendarAnchor = anchor }
        case "setHourHeight":
            preferences.hourHeight = try a.double("value")
        case "connectCalendar":
            Task { [model] in
                await model.eventKit.requestAccess()
                model.refreshBusyEvents()
            }

        // Selection and detail
        case "select":
            model.selection = Set(try a.strings("ids"))
        case "inspect":
            model.inspect(a.optionalString("id"))

        // Projects and tags
        case "createProject":
            let id = model.createProject(
                name: try a.string("name"),
                colorHex: a.optionalString("color") ?? Palette.defaultProjectColor
            )
            if let id { model.query.selection = .project(id) }
            return ["id": id ?? ""]
        case "updateProject":
            guard var project = model.projects.first(where: { $0.id == a.optionalString("id") }) else { break }
            if let name = a.optionalString("name")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty { project.name = name }
            if let color = a.optionalString("color") { project.colorHex = color }
            model.update(project)
        case "deleteProject":
            model.deleteProject(id: try a.string("id"))
        case "createTag":
            let id = model.createTag(name: try a.string("name"), colorHex: a.optionalString("color"))
            if let id { model.query.selection = .tag(id) }
            return ["id": id ?? ""]
        case "updateTag":
            guard var tag = model.tags.first(where: { $0.id == a.optionalString("id") }) else { break }
            if let name = a.optionalString("name")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty { tag.name = name }
            if let color = a.optionalString("color") { tag.colorHex = color }
            model.update(tag)
        case "deleteTag":
            model.deleteTag(id: try a.string("id"))

        // Undo
        case "undo":
            model.undoManager?.undo()
        case "redo":
            model.undoManager?.redo()

        // The page's own layout
        case "setHours":
            defaults.set(try a.bool("value"), forKey: WebInterface.Key.hours)
            arrangementChanged()
        case "setLayout":
            guard let mode = WorkspaceMode(rawValue: try a.string("value")) else { throw badValue() }
            defaults.set(mode.rawValue, forKey: WebInterface.Key.layout)
            arrangementChanged()
        case "setSidebar":
            defaults.set(try a.bool("value"), forKey: WebInterface.Key.showsSidebar)
            arrangementChanged()
        case "setSizes":
            guard let sizes = args["sizes"] as? [String: Any] else { throw badValue() }
            defaults.set(sizes, forKey: WebInterface.Key.sizes)
            arrangementChanged()

        default:
            throw Failure(message: "The page asked for “\(action)”, which this version of Cadence does not know.")
        }
        return NSNull()
    }

    private func badValue() -> Failure { Failure(message: "That is not one of the choices.") }

    /// Read fresh rather than taken from the page, which only ever holds the
    /// fields it draws.
    /// Not part of `state()`: what one person is looking for is nobody else's
    /// business, and the state is sent to everything that is watching.
    private func search(_ text: String) throws -> [String: Any] {
        let limit = 30
        let now = Date()
        let hits = try model.database.writer.read { db in
            try TodoRepository.search(db, text, limit: limit + 1)
        }
        return [
            "more": hits.count > limit,
            "tasks": hits.prefix(limit).map { hit in
                let todo = hit.todo
                var out: [String: Any] = [
                    "id": todo.id,
                    "title": todo.title,
                    "status": todo.status.rawValue,
                    "closed": todo.status.isTerminal,
                ]
                if let project = hit.project { out["project"] = ["name": project.name, "color": project.colorHex] }
                if let parent = hit.parentTitle { out["parent"] = parent }
                if let excerpt = hit.excerpt { out["excerpt"] = excerpt }
                if let day = todo.status.isTerminal ? todo.completedAt : todo.dueAt {
                    let label = Format.due(day, now: now)
                    out["day"] = ["text": label.text, "tone": todo.status.isTerminal ? "neutral" : tone(label.tone)]
                }
                return out
            },
        ]
    }

    private func todo(_ id: String) throws -> Todo? {
        try model.database.writer.read { db in try TodoRepository.fetch(db, id: id) }
    }

    private func projectID(named name: String?) -> String? {
        guard let name else { return nil }
        return model.projects.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id
            ?? model.projects.first { $0.name.localizedCaseInsensitiveContains(name) }?.id
    }
}

/// What an action was sent, read with the error a person can act on.
private struct Arguments {
    var values: [String: Any]

    init(_ values: [String: Any]) { self.values = values }

    private func missing(_ key: String) -> WebBridge.Failure {
        WebBridge.Failure(message: "The page left out “\(key)”.")
    }

    func optionalString(_ key: String) -> String? { values[key] as? String }
    func optionalStrings(_ key: String) -> [String]? { values[key] as? [String] }
    func optionalInt(_ key: String) -> Int? { (values[key] as? NSNumber)?.intValue }
    func optionalBool(_ key: String) -> Bool? { (values[key] as? NSNumber)?.boolValue }
    func optionalDate(_ key: String) -> Date? {
        (values[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    func string(_ key: String) throws -> String {
        guard let value = optionalString(key) else { throw missing(key) }
        return value
    }

    func int(_ key: String) throws -> Int {
        guard let value = optionalInt(key) else { throw missing(key) }
        return value
    }

    func double(_ key: String) throws -> Double {
        guard let value = (values[key] as? NSNumber)?.doubleValue else { throw missing(key) }
        return value
    }

    func bool(_ key: String) throws -> Bool {
        guard let value = optionalBool(key) else { throw missing(key) }
        return value
    }

    func date(_ key: String) throws -> Date {
        guard let value = optionalDate(key) else { throw missing(key) }
        return value
    }

    func strings(_ key: String) throws -> [String] {
        guard let value = values[key] as? [String] else { throw missing(key) }
        return value
    }
}
