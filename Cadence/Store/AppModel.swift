import Foundation
import GRDB
import Observation

/// The single object views read from and write through. Reads are database
/// observations (so any write, from anywhere, refreshes the UI); writes go
/// through `mutate`, which snapshots before/after and registers one undo step.
@MainActor
@Observable
final class AppModel {

    // MARK: - State

    private(set) var rows: [TodoDetail] = []
    private(set) var projects: [Project] = []
    private(set) var tags: [Tag] = []
    private(set) var smartCounts: [SmartList: Int] = [:]
    private(set) var projectCounts: [String: Int] = [:]
    private(set) var tagCounts: [String: Int] = [:]

    var query = TodoQuery() {
        didSet {
            guard oldValue != query else { return }
            syncViewOptions(from: oldValue)
            restartListObservation()
            // The badges are counted with the same flag, so they have to be
            // recounted when it moves. Nothing else in the query reaches them.
            if oldValue.showsOverdue != query.showsOverdue { startCatalogObservation() }
        }
    }

    /// Whether work already late counts as today's.
    ///
    /// The flag itself lives on `Preferences`, because the menu bar agenda and
    /// the status item read it too and three surfaces disagreeing about what
    /// "today" holds is worse than any of the three answers. Setting it here
    /// rather than on `Preferences` directly is what keeps `query` — and so the
    /// list observation and the badges — in step with it.
    var showsOverdue: Bool {
        get { query.showsOverdue }
        set {
            guard newValue != query.showsOverdue else { return }
            Preferences.shared.showsOverdue = newValue
            query.showsOverdue = newValue
        }
    }

    /// Guards the re-entry in `syncViewOptions`: loading a list's stored
    /// grouping writes to `query`, which lands back in this same `didSet`.
    private var isApplyingViewOptions = false

    /// Grouping and sorting belong to the list you are looking at. Switching
    /// lists loads that list's choices; changing them saves against it.
    private func syncViewOptions(from oldValue: TodoQuery) {
        guard !isApplyingViewOptions else { return }

        if oldValue.selection != query.selection {
            isApplyingViewOptions = true
            defer { isApplyingViewOptions = false }
            if let stored = Preferences.shared.viewOptions(for: query.selection) {
                query.grouping = stored.grouping
                query.sort = stored.sort
            } else {
                query.grouping = .none
                query.sort = .manual
            }
        } else if oldValue.grouping != query.grouping || oldValue.sort != query.sort {
            Preferences.shared.setViewOptions(
                grouping: query.grouping,
                sort: query.sort,
                for: query.selection
            )
        }
    }

    /// Selected task ids. Multi-select drives the bulk actions in the
    /// context menu.
    ///
    /// While the detail panel is open it follows this, so the second click
    /// that used to be needed to open detail is only needed once: after that a
    /// single click re-points the panel you are already looking at. Opening on
    /// the *first* single click was the obvious reading of the complaint and
    /// is the wrong fix — a single click is also how you select a row to drag,
    /// to complete, or to arrow through, and every one of those would throw a
    /// window at you.
    var selection: Set<String> = [] {
        didSet {
            guard oldValue != selection, inspectedID != nil else { return }
            // Clicking empty space clears the selection, and a panel about
            // nothing should not stay up — that is the other half of "I have
            // to close it by hand".
            guard selection.count == 1, let followed = selection.first else {
                if selection.isEmpty { inspectedID = nil }
                return
            }
            inspectedID = followed
        }
    }

    /// The task whose floating detail panel is open, if any.
    var inspectedID: String? {
        didSet { if oldValue != inspectedID { restartInspectedProgressObservation() } }
    }

    /// Bumped every time detail is *asked for* — a double-click, ⌘I, a
    /// `cadence://` link — as opposed to the panel quietly following your
    /// selection. The panel repositions itself for a request and stays where
    /// it is while following: one that slid to the pointer on every click
    /// would make arrowing down a list a moving target.
    private(set) var inspectRequests = 0

    /// Open detail for a task, or close it with nil.
    func inspect(_ id: String?) {
        inspectRequests += 1
        inspectedID = id
    }

    /// The inspected task's timeline. Observed rather than read once, so the
    /// panel updates while a timer runs beneath it.
    var inspectedEntries: [ProgressEntry] = []

    var errorMessage: String?

    /// Set by the root view from the SwiftUI environment.
    var undoManager: UndoManager?

    // MARK: - Calendar state

    /// Most tasks have a day and no time, so a month of days comes first.
    var calendarScale: CalendarScale = .month {
        didSet {
            guard oldValue != calendarScale else { return }
            restartCalendarObservation()
            onScaleChange?(calendarScale)
        }
    }
    /// Whoever remembers it: the window does, and a server has nobody to.
    @ObservationIgnored var onScaleChange: ((CalendarScale) -> Void)?

    var calendarAnchor: Date = Date() {
        didSet {
            if !Calendar.current.isDate(oldValue, inSameDayAs: calendarAnchor) {
                restartCalendarObservation()
            }
        }
    }

    // Written only by the calendar observation in AppModel+Calendar.swift,
    // which is a different file — hence no `private(set)`.
    var scheduledBlocks: [ScheduledBlock] = []
    /// Time actually recorded inside the visible range, drawn beside the plan.
    var trackedSessions: [TrackedSession] = []
    var unscheduled: [TodoDetail] = []
    /// Tasks due within the visible range, shown in the all-day lane.
    var dueInRange: [TodoDetail] = []

    /// Ticks once a minute. Views that show "now" read this instead of each
    /// creating their own timer.
    private(set) var clock: Date = Date()

    /// Everything scheduled from today onwards, for the menu bar. Kept separate
    /// from `scheduledBlocks`, which follows whatever week the calendar is
    /// showing — the menu bar must not change when you navigate to March.
    var agendaItems: [AgendaItem] = []
    /// Rows for the menu bar when it is pointed at something other than the
    /// agenda. Written only by the observation in AppModel+Agenda.swift.
    var menuBarRows: [TodoDetail] = []
    var selectedBlockID: String?

    /// Sessions running right now, newest first — several are allowed, since
    /// real work interleaves. Held here rather than in the list rows so the
    /// menu bar and the calendar see them whatever list is on screen.
    var runningEntries: [ProgressEntry] = []

    let eventKit = EventKitService()
    private(set) var calendarSync: CalendarSyncService!
    private(set) var remindersSync: RemindersSyncService!

    // MARK: - Derived

    var selectedDetails: [TodoDetail] {
        var found: [TodoDetail] = []
        for row in rows {
            if selection.contains(row.id) { found.append(row) }
            found.append(contentsOf: row.children.filter { selection.contains($0.id) })
        }
        return found
    }

    var sections: [TodoSection] { TodoGrouper.sections(rows: rows, query: query) }

    var isEmpty: Bool { rows.isEmpty }

    // MARK: - Lifecycle

    let database: AppDatabase
    private var listCancellable: AnyDatabaseCancellable?
    private var catalogCancellable: AnyDatabaseCancellable?
    var calendarCancellable: AnyDatabaseCancellable?
    var agendaCancellable: AnyDatabaseCancellable?
    var menuBarCancellable: AnyDatabaseCancellable?
    var runningCancellable: AnyDatabaseCancellable?
    var inspectedProgressCancellable: AnyDatabaseCancellable?
    /// When the Mac last went to sleep, so a timer left running through it can
    /// be cut back to the last moment anyone was actually at the keyboard.
    var wentToSleepAt: Date?
    var sleepObserver: (any NSObjectProtocol)?
    var wakeObserver: (any NSObjectProtocol)?
    private var publishTask: Task<Void, Never>?
    var remindersTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    /// Infrastructure, not state: nothing renders it, and `@Observable` would
    /// otherwise rewrite it into a tracked property for no reader.
    @ObservationIgnored private var externalChanges: ExternalChangeWatch?
    /// The day the agenda window was built for, so it can be rebuilt at midnight.
    var agendaAnchorDay: Date = Calendar.current.startOfDay(for: Date())

    init(database: AppDatabase) {
        self.database = database
        self.calendarSync = CalendarSyncService(store: eventKit.store, database: database)
        eventKit.managedCalendarID = calendarSync.managedCalendarID
        self.remindersSync = RemindersSyncService(store: eventKit.store, database: database)
        // A tick on the phone arrives as a store change, with nothing in the
        // app having happened.
        eventKit.onStoreChanged = { [weak self] in self?.scheduleRemindersSync() }
        // The list you left the app on keeps how you had it arranged.
        isApplyingViewOptions = true
        query.showsOverdue = Preferences.shared.showsOverdue
        if let stored = Preferences.shared.viewOptions(for: query.selection) {
            query.grouping = stored.grouping
            query.sort = stored.sort
        }
        isApplyingViewOptions = false
        restartListObservation()
        startCatalogObservation()
        restartCalendarObservation()
        restartAgendaObservation()
        restartMenuBarObservation()
        restartRunningObservation()
        startAbandonedTimerWatch()
        startClock()
        startExternalChangeWatch()
    }

    // MARK: - Writes from outside this process

    /// Keeps the window honest about what the `cadence` command has done.
    ///
    /// Every observation is restarted rather than any one of them being
    /// patched: a command can have changed tasks, projects, blocks and
    /// recorded time in the same transaction, and there is no cheap way to ask
    /// which. Re-reading everything is a handful of indexed queries and only
    /// happens when something really did change.
    private func startExternalChangeWatch() {
        externalChanges = ExternalChangeWatch(database: database) { [weak self] in
            MainActor.assumeIsolated { self?.reloadFromDisk() }
        }
        externalChanges?.resume()
    }

    func resumeExternalChangeWatch() { externalChanges?.resume() }
    func suspendExternalChangeWatch() { externalChanges?.suspend() }

    /// Told when something outside this process has written: the observations
    /// anybody else holds went stale with ours.
    @ObservationIgnored var onExternalChange: [() -> Void] = []

    func reloadFromDisk() {
        defer { onExternalChange.forEach { $0() } }
        restartListObservation()
        startCatalogObservation()
        restartCalendarObservation()
        restartAgendaObservation()
        restartMenuBarObservation()
        restartRunningObservation()
    }

    private func startClock() {
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.clock = Date()
                self.refreshAgendaIfDayChanged()
                self.truncateAbandonedTimers()
            }
        }
    }

    func restartListObservation() {
        let query = self.query
        let observation = ValueObservation.tracking { db in
            try TodoRepository.fetchDetails(db, query: query)
        }
        listCancellable = observation.start(
            in: database.writer,
            onError: { [weak self] error in
                MainActor.assumeIsolated { self?.errorMessage = error.localizedDescription }
            },
            onChange: { [weak self] rows in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.rows = rows
                    let visible = Set(rows.flatMap { [$0.id] + $0.children.map(\.id) })
                    self.selection.formIntersection(visible)
                }
            }
        )
    }

    func startCatalogObservation() {
        let showsOverdue = query.showsOverdue
        let observation = ValueObservation.tracking { db in
            Catalog(
                projects: try CatalogRepository.projects(db),
                tags: try CatalogRepository.tags(db),
                smartCounts: try TodoRepository.counts(db, showsOverdue: showsOverdue),
                projectCounts: try CatalogRepository.openCountsByProject(db),
                tagCounts: try CatalogRepository.usageCountsByTag(db)
            )
        }
        catalogCancellable = observation.start(
            in: database.writer,
            onError: { [weak self] error in
                MainActor.assumeIsolated { self?.errorMessage = error.localizedDescription }
            },
            onChange: { [weak self] catalog in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.projects = catalog.projects
                    self.tags = catalog.tags
                    self.smartCounts = catalog.smartCounts
                    self.projectCounts = catalog.projectCounts
                    self.tagCounts = catalog.tagCounts
                    self.dropMenuBarScopeIfGone()
                }
            }
        )
    }

    private struct Catalog: Equatable {
        var projects: [Project]
        var tags: [Tag]
        var smartCounts: [SmartList: Int]
        var projectCounts: [String: Int]
        var tagCounts: [String: Int]
    }

    // MARK: - Task mutations

    @discardableResult
    func createTodo(
        title: String,
        status: TodoStatus? = nil,
        projectID: String? = nil,
        tagNames: [String] = [],
        priority: Priority = .none,
        estimateMinutes: Int? = nil,
        dueAt: Date? = nil,
        scheduledAt: Date? = nil,
        parentID: String? = nil,
        notes: String = "",
        repeats: RepeatRule? = nil,
        context: CaptureContext? = nil
    ) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // A new task inherits the context you are looking at: its project, its
        // tag, and — if the list is a day — its date. "You" is the window by
        // default, but the menu bar shows a list of its own and files into
        // that one instead, so a caller can say which context it means.
        // Getting this from `query` unconditionally meant a task typed into
        // the menu bar inherited whatever the main window happened to be on,
        // which is how one added from Today's popover could land in a project
        // with no date at all — and so appear in neither list.
        let inherited = context ?? CaptureContext(
            projectID: currentProjectID,
            tagNames: currentTagNames,
            dueAt: currentDefaultDate
        )
        let contextProject = projectID ?? inherited.projectID
        let contextTags = tagNames.isEmpty ? inherited.tagNames : tagNames
        let dueAt = dueAt ?? (scheduledAt == nil ? inherited.dueAt : nil)
        var todo = Todo(
            title: trimmed,
            notes: notes,
            status: status ?? .todo,
            priority: priority,
            estimateMinutes: estimateMinutes,
            projectID: contextProject,
            parentID: parentID,
            dueAt: dueAt
        )
        if let repeats {
            let today = Calendar.current.startOfDay(for: Date())
            let first = scheduledAt ?? todo.dueAt ?? repeats.first(onOrAfter: today, calendar: .current)
            todo.dueAt = first
            todo.setRepeat(repeats, on: first, calendar: .current)
        }

        mutate("New Task", affecting: [todo.id]) { [todo] db in
            let tagIDs = try contextTags.map { try CatalogRepository.findOrCreateTag(db, named: $0).id }
            try TodoRepository.insert(db, todo, tagIDs: tagIDs)
            if let scheduledAt {
                let minutes = estimateMinutes ?? 30
                try TodoRepository.insertBlock(db, TimeBlock(
                    taskID: todo.id,
                    startAt: scheduledAt,
                    endAt: scheduledAt.addingTimeInterval(TimeInterval(minutes * 60))
                ))
            }
        }
        return todo.id
    }

    func update(_ todo: Todo, actionName: String = "Edit Task") {
        mutate(actionName, affecting: [todo.id]) { db in
            try TodoRepository.update(db, todo)
        }
    }

    func toggleCompleted(_ id: String) {
        mutate("Complete Task", affecting: [id], makingNext: true) { db in
            guard let todo = try TodoRepository.fetch(db, id: id) else { return }
            if todo.isCompleted {
                try TodoRepository.setStatus(db, id: id, status: .todo)
            } else {
                try TodoRepository.complete(db, id: id)
            }
        }
    }

    func setStatus(_ status: TodoStatus, for ids: [String]) {
        mutate(status == .done ? "Complete Task" : "Change Status", affecting: ids, makingNext: true) { db in
            for id in ids { try TodoRepository.setStatus(db, id: id, status: status) }
        }
    }

    /// Looked at and left as it is: for a task that has gone quiet, which is
    /// then not asked about again until it has been quiet for as long again.
    func keep(ids: [String]) {
        mutate("Keep Task", affecting: ids) { db in
            for todo in try TodoRepository.fetch(db, ids: ids) { try TodoRepository.update(db, todo) }
        }
    }

    func delete(ids: [String]) {
        guard !ids.isEmpty else { return }
        mutate(ids.count == 1 ? "Delete Task" : "Delete Tasks", affecting: ids) { db in
            for id in ids { try TodoRepository.delete(db, id: id) }
        }
        selection.subtract(ids)
    }

    func setProject(_ projectID: String?, for ids: [String]) {
        mutate("Change Project", affecting: ids) { db in
            for id in ids {
                guard var todo = try TodoRepository.fetch(db, id: id) else { continue }
                todo.projectID = projectID
                if todo.status == .inbox && projectID != nil { todo.status = .todo }
                try TodoRepository.update(db, todo)
            }
        }
    }

    func setTags(_ tagIDs: [String], for ids: [String]) {
        mutate("Change Tags", affecting: ids) { db in
            for id in ids { try TodoRepository.setTags(db, taskID: id, tagIDs: tagIDs) }
        }
    }

    func toggleTag(_ tagID: String, for ids: [String]) {
        mutate("Change Tags", affecting: ids) { db in
            for id in ids {
                let existing = try String.fetchAll(
                    db,
                    sql: "SELECT tagID FROM task_tag WHERE taskID = ?",
                    arguments: [id]
                )
                let next = existing.contains(tagID)
                    ? existing.filter { $0 != tagID }
                    : existing + [tagID]
                try TodoRepository.setTags(db, taskID: id, tagIDs: next)
            }
        }
    }

    /// What dropping a task onto a sidebar row means.
    func applyDrop(_ selection: SidebarSelection, to ids: [String]) {
        guard !ids.isEmpty else { return }
        switch selection {
        case .smart(.today):
            moveToDay(Date(), for: ids)
        case .smart(.upcoming):
            if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
                moveToDay(tomorrow, for: ids)
            }
        case .smart(.anytime), .smart(.stalled):
            // Stalled is an observation, not a place: dropping onto it can only
            // mean "take the date off", the same as Anytime.
            setDueDate(nil, for: ids)
        case .smart(.review):
            // Somewhere to look from, and not a place: the page offers no drop.
            break
        case .smart(.logbook):
            setStatus(.done, for: ids)
        case .project(let id):
            setProject(id, for: ids)
        case .tag(let id):
            addTag(id, to: ids)
        }
    }

    /// The single date a task has. With a time it becomes a block on the grid;
    /// without one it is an all-day item; nil clears both.
    func setWhen(_ date: Date?, includesTime: Bool, for ids: [String]) {
        let fallback = Preferences.shared.defaultEstimateMinutes
        mutate(date == nil ? "Clear Date" : "Set Date", affecting: ids) { db in
            for id in ids {
                guard var todo = try TodoRepository.fetch(db, id: id) else { continue }

                guard let date else {
                    todo.dueAt = nil
                    try TodoRepository.update(db, todo)
                    try db.execute(sql: "DELETE FROM time_block WHERE taskID = ?", arguments: [id])
                    continue
                }

                if includesTime {
                    let minutes = max(5, todo.estimateMinutes ?? fallback)
                    try TodoRepository.insertBlock(db, TimeBlock(
                        taskID: id,
                        startAt: date,
                        endAt: date.addingTimeInterval(TimeInterval(minutes * 60))
                    ))
                } else {
                    try db.execute(sql: "DELETE FROM time_block WHERE taskID = ?", arguments: [id])
                    todo.dueAt = Calendar.current.startOfDay(for: date)
                    try TodoRepository.update(db, todo)
                }
            }
        }
        scheduleCalendarPublish()
    }

    /// Moves a task to another day, keeping its time of day if it had one.
    /// Dragging a 10am task from Wednesday to Friday should still be 10am.
    func moveToDay(_ day: Date, for ids: [String]) {
        mutate("Change Date", affecting: ids) { db in
            for id in ids {
                try TodoRepository.moveToDay(db, id: id, day: day)
            }
        }
        scheduleCalendarPublish()
    }

    /// Drops tasks between two rows in manual order, and — when the rows belong
    /// to a day — onto that day, in one step. Two undo steps for one drag would
    /// leave a half-applied move behind the first ⌘Z.
    func reorder(_ ids: [String], relativeTo targetID: String, placeAfter: Bool, day: Date? = nil) {
        let ids = ids.filter { $0 != targetID }
        guard !ids.isEmpty else { return }
        mutate("Reorder", affecting: ids) { db in
            if let day {
                for id in ids { try TodoRepository.moveToDay(db, id: id, day: day) }
            }
            try TodoRepository.reorder(db, ids: ids, relativeTo: targetID, placeAfter: placeAfter)
        }
        scheduleCalendarPublish()
    }

    func setDueDate(_ date: Date?, for ids: [String]) {
        setWhen(date, includesTime: false, for: ids)
    }

    func setRepeat(_ rule: RepeatRule?, for id: String) {
        mutate(rule == nil ? "Stop Repeating" : "Change Repeat", affecting: [id]) { db in
            try TodoRepository.setRepeat(db, id: id, rule: rule)
        }
    }

    /// Attach a tag by name, creating it if it is new.
    ///
    /// One transaction, not `createTag` followed by `addTag`, because those are
    /// two `mutate` calls and so two undo steps — and typing a tag name is one
    /// action. (The tag itself survives an undo, which is the same thing quick
    /// capture's `#tag` does: the link is what was undone, and a tag with
    /// nothing on it is visible in the sidebar and removable there.)
    ///
    /// The name is matched case-insensitively by `findOrCreateTag`, so typing
    /// one that already exists attaches it rather than making a near-duplicate.
    func addTag(named name: String, to ids: [String]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutate("Add Tag", affecting: ids) { db in
            let tag = try CatalogRepository.findOrCreateTag(db, named: trimmed)
            for id in ids {
                let existing = try String.fetchAll(
                    db,
                    sql: "SELECT tagID FROM task_tag WHERE taskID = ?",
                    arguments: [id]
                )
                guard !existing.contains(tag.id) else { continue }
                try TodoRepository.setTags(db, taskID: id, tagIDs: existing + [tag.id])
            }
        }
    }

    /// Drop-onto-tag adds rather than toggles: dropping the same task twice
    /// should not silently remove the tag.
    func addTag(_ tagID: String, to ids: [String]) {
        mutate("Add Tag", affecting: ids) { db in
            for id in ids {
                let existing = try String.fetchAll(
                    db,
                    sql: "SELECT tagID FROM task_tag WHERE taskID = ?",
                    arguments: [id]
                )
                guard !existing.contains(tagID) else { continue }
                try TodoRepository.setTags(db, taskID: id, tagIDs: existing + [tagID])
            }
        }
    }

    /// Estimate and block length are one value: setting one resizes the other.
    func setEstimate(_ minutes: Int?, for ids: [String]) {
        mutate("Change Estimate", affecting: ids) { db in
            for id in ids {
                try TodoRepository.setEstimate(db, taskID: id, minutes: minutes)
            }
        }
        scheduleCalendarPublish()
    }

    /// Pushes a task's block later, keeping its length. Used by the Snooze
    /// action on a notification.
    func snooze(taskID: String, byMinutes minutes: Int) {
        mutate("Snooze", affecting: [taskID]) { db in
            guard var block = try TimeBlock.fetchAll(
                db,
                sql: "SELECT * FROM time_block WHERE taskID = ? ORDER BY startAt",
                arguments: [taskID]
            ).first else { return }

            let shift = TimeInterval(minutes * 60)
            let duration = block.endAt.timeIntervalSince(block.startAt)
            let start = block.startAt.addingTimeInterval(shift)
            // Measured from the block's *current* day: using the new start
            // means a block already pushed past midnight measures against the
            // following day and the guard never fires.
            let endOfDay = Calendar.current
                .startOfDay(for: block.startAt)
                .addingTimeInterval(86_400)
            guard start.addingTimeInterval(duration) <= endOfDay else { return }

            block.startAt = start
            block.endAt = start.addingTimeInterval(duration)
            try TodoRepository.updateBlock(db, block)
        }
        scheduleCalendarPublish()
    }

    func setPriority(_ priority: Priority, for ids: [String]) {
        mutate("Change Priority", affecting: ids) { db in
            for id in ids {
                guard var todo = try TodoRepository.fetch(db, id: id) else { continue }
                todo.priority = priority
                try TodoRepository.update(db, todo)
            }
        }
    }

    @discardableResult
    func addSubtask(to parentID: String, title: String = "") -> String? {
        createTodo(title: title.isEmpty ? "New Subtask" : title, status: .todo, parentID: parentID)
    }

    /// Moves `id` to sit directly after `targetID` in manual order.
    func move(_ id: String, after targetID: String?) {
        mutate("Reorder", affecting: [id]) { db in
            guard var todo = try TodoRepository.fetch(db, id: id) else { return }
            guard let targetID, let target = try TodoRepository.fetch(db, id: targetID) else {
                todo.sortOrder = try TodoRepository.nextSortOrder(db, parentID: todo.parentID)
                try TodoRepository.update(db, todo)
                return
            }
            let nextOrder = try Double.fetchOne(db, sql: """
                SELECT MIN(sortOrder) FROM task
                WHERE sortOrder > ? AND parentID IS ? AND id <> ?
                """, arguments: [target.sortOrder, todo.parentID, id])
            todo.sortOrder = (target.sortOrder + (nextOrder ?? target.sortOrder + 2000)) / 2
            try TodoRepository.update(db, todo)
        }
    }

    // MARK: - Catalog mutations

    @discardableResult
    func createProject(name: String, colorHex: String = Palette.defaultProjectColor) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let project = Project(name: trimmed, colorHex: colorHex)
        write { db in try CatalogRepository.insert(db, project) }
        return project.id
    }

    func update(_ project: Project) {
        write { db in try CatalogRepository.update(db, project) }
    }

    func deleteProject(id: String) {
        write { db in try CatalogRepository.deleteProject(db, id: id) }
        if query.selection == .project(id) { query.selection = .smart(.today) }
    }

    @discardableResult
    func createTag(name: String, colorHex: String? = nil) -> String? {
        var created: String?
        write { db in
            created = try CatalogRepository
                .findOrCreateTag(db, named: name, colorHex: colorHex)
                .id
        }
        return created
    }

    func update(_ tag: Tag) {
        write { db in try CatalogRepository.update(db, tag) }
    }

    func deleteTag(id: String) {
        write { db in try CatalogRepository.deleteTag(db, id: id) }
        if query.selection == .tag(id) { query.selection = .smart(.today) }
    }

    // MARK: - Context from the current selection

    /// The project a newly-created task should land in, given what is on screen.
    var currentProjectID: String? {
        if case .project(let id) = query.selection { return id }
        return nil
    }

    /// The date a task created in the current list should get. Nil where the
    /// list says nothing about when — a project or tag is not a day.
    var currentDefaultDate: Date? {
        AppModel.defaultDate(for: query.selection)
    }

    /// Pure so the menu bar can ask the same question about *its* list.
    static func defaultDate(
        for selection: SidebarSelection,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        switch selection {
        case .smart(.today):
            return calendar.startOfDay(for: now)
        case .smart(.upcoming), .smart(.review):
            return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        case .smart(.anytime), .smart(.stalled), .smart(.logbook), .project, .tag:
            return nil
        }
    }

    var currentTagNames: [String] {
        if case .tag(let id) = query.selection, let tag = tags.first(where: { $0.id == id }) {
            return [tag.name]
        }
        return []
    }

    /// The task the floating panel is showing. Falls back to the database
    /// because a calendar block's task is often not in the visible list.
    var inspectedDetail: TodoDetail? {
        guard let inspectedID else { return nil }
        if let found = detail(for: inspectedID) { return found }
        return try? database.writer.read { db in
            try TodoRepository.fetchDetail(db, id: inspectedID)
        }
    }

    func detail(for id: String) -> TodoDetail? {
        for row in rows {
            if row.id == id { return row }
            if let child = row.children.first(where: { $0.id == id }) { return child }
        }
        return nil
    }

    // MARK: - Write plumbing

    /// Coalesces publishing: a rename, a drag and an undo in quick succession
    /// should produce one reconcile, not three.
    func scheduleCalendarPublish() {
        publishTask?.cancel()
        publishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.publishToCalendar()
        }
        scheduleRemindersSync()
    }

    func write(_ work: (Database) throws -> Void) {
        do {
            try database.writer.write(work)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Runs `work` in one transaction, capturing before/after snapshots of the
    /// affected tasks so the whole thing collapses into a single undo step.
    /// Undoing re-registers the inverse, which gives redo for free.
    ///
    /// `makingNext` when it may finish a repeating task, which makes another
    /// one: that is part of the same step, and goes when it is undone.
    func mutate(
        _ actionName: String,
        affecting ids: [String],
        makingNext: Bool = false,
        _ work: @escaping (Database) throws -> Void
    ) {
        do {
            let (before, after) = try database.writer.write { db -> ([TodoSnapshot], [TodoSnapshot]) in
                let ids = try makingNext ? ids + TodoRepository.successorIDs(db, of: ids) : ids
                let before = try TodoSnapshot.capture(db, ids: ids)
                try work(db)
                // Capture the same id set afterwards, plus anything newly created
                // underneath it, so undo removes children the work added.
                let after = try TodoSnapshot.capture(db, ids: before.map(\.id))
                return (before, after)
            }
            registerUndo(actionName: actionName, restore: before, redo: after)
            scheduleCalendarPublish()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func registerUndo(actionName: String, restore: [TodoSnapshot], redo: [TodoSnapshot]) {
        guard let undoManager else { return }
        undoManager.setActionName(actionName)
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.applySnapshots(restore, actionName: actionName, inverse: redo)
            }
        }
    }

    private func applySnapshots(_ snapshots: [TodoSnapshot], actionName: String, inverse: [TodoSnapshot]) {
        do {
            try database.writer.write { db in try TodoSnapshot.restore(db, snapshots) }
            registerUndo(actionName: actionName, restore: inverse, redo: snapshots)
            scheduleCalendarPublish()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Snapshots

/// A task and everything owned by it, as it existed at a point in time.
/// `todo == nil` means "this id did not exist", so restoring deletes it.
struct TodoSnapshot {
    var id: String
    var todo: Todo?
    var tagIDs: [String]
    var blocks: [TimeBlock]
    /// Captured too, so undoing a delete brings back what the task recorded —
    /// the timeline cascades away with its task and cannot be rebuilt.
    var progress: [ProgressEntry] = []

    /// Expands `ids` with every descendant, so a cascade delete or a
    /// complete-the-children edit can be undone whole.
    static func capture(_ db: Database, ids: [String]) throws -> [TodoSnapshot] {
        var expanded: [String] = []
        var seen = Set<String>()
        var frontier = ids
        while !frontier.isEmpty {
            let fresh = frontier.filter { seen.insert($0).inserted }
            expanded.append(contentsOf: fresh)
            guard !fresh.isEmpty else { break }
            frontier = try String.fetchAll(
                db,
                sql: "SELECT id FROM task WHERE parentID IN (\(placeholders(fresh.count)))",
                arguments: StatementArguments(fresh)
            )
        }

        return try expanded.map { id in
            let todo = try TodoRepository.fetch(db, id: id)
            let tagIDs = try String.fetchAll(
                db,
                sql: "SELECT tagID FROM task_tag WHERE taskID = ?",
                arguments: [id]
            )
            let blocks = try TimeBlock.fetchAll(
                db,
                sql: "SELECT * FROM time_block WHERE taskID = ?",
                arguments: [id]
            )
            return TodoSnapshot(
                id: id,
                todo: todo,
                tagIDs: tagIDs,
                blocks: blocks,
                progress: try ProgressRepository.entries(db, taskID: id)
            )
        }
    }

    static func restore(_ db: Database, _ snapshots: [TodoSnapshot]) throws {
        // Parents first, so a re-inserted child's foreign key resolves.
        let ordered = snapshots.sorted { lhs, rhs in
            (lhs.todo?.parentID == nil ? 0 : 1) < (rhs.todo?.parentID == nil ? 0 : 1)
        }
        for snapshot in ordered {
            guard let todo = snapshot.todo else {
                try TodoRepository.delete(db, id: snapshot.id)
                continue
            }
            try todo.save(db)
            try TodoRepository.setTags(db, taskID: todo.id, tagIDs: snapshot.tagIDs)
            try db.execute(sql: "DELETE FROM time_block WHERE taskID = ?", arguments: [todo.id])
            for block in snapshot.blocks { try block.insert(db) }
            try db.execute(sql: "DELETE FROM progress_entry WHERE taskID = ?", arguments: [todo.id])
            for entry in snapshot.progress { try entry.insert(db) }
        }
    }
}
