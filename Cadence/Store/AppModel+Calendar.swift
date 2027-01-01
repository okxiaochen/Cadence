import Foundation
import GRDB

/// Calendar reads and block mutations. Writes go through the same `mutate`
/// as everything else, so a drag is one undo step and an AI turn in M3 will be
/// indistinguishable from it at the storage layer.
extension AppModel {

    // MARK: - Visible range

    var visibleDays: [Date] {
        calendarScale.days(anchoredAt: calendarAnchor)
    }

    var visibleRange: DateInterval {
        let days = visibleDays
        let calendar = Calendar.current
        guard let first = days.first, let last = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: last)
        else {
            let start = calendar.startOfDay(for: calendarAnchor)
            return DateInterval(start: start, end: start.addingTimeInterval(86_400))
        }
        return DateInterval(start: first, end: end)
    }

    func restartCalendarObservation() {
        let range = visibleRange
        let observation = ValueObservation.tracking { db in
            CalendarSnapshot(
                blocks: try TodoRepository.scheduledBlocks(db, in: range),
                sessions: try ProgressRepository.sessions(db, in: range),
                unscheduled: try TodoRepository.unscheduled(db),
                due: try TodoRepository.allDay(db, in: range, includingDone: true)
            )
        }
        calendarCancellable = observation.start(
            in: database.writer,
            onError: { [weak self] error in
                MainActor.assumeIsolated { self?.errorMessage = error.localizedDescription }
            },
            onChange: { [weak self] snapshot in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scheduledBlocks = snapshot.blocks
                    self.trackedSessions = snapshot.sessions
                    self.unscheduled = snapshot.unscheduled
                    self.dueInRange = snapshot.due
                    if let selected = self.selectedBlockID,
                       !snapshot.blocks.contains(where: { $0.id == selected }) {
                        self.selectedBlockID = nil
                    }
                }
            }
        )
        refreshBusyEvents()
    }

    /// Publishes the sync window to Apple Calendar. Cheap and idempotent when
    /// nothing changed, so it is safe to call after every mutation.
    func publishToCalendar() {
        guard calendarSync.isEnabled, !AppDatabase.isScratch else { return }
        let report = calendarSync.reconcile()
        eventKit.managedCalendarID = calendarSync.managedCalendarID
        if let error = calendarSync.lastError { errorMessage = error }
        if !report.isEmpty { refreshBusyEvents() }
    }

    func refreshBusyEvents() {
        eventKit.load(range: visibleRange, hiddenCalendarIDs: Preferences.shared.hiddenCalendarIDs)
    }

    // MARK: - Navigation

    func goToToday() {
        calendarAnchor = Date()
    }

    func stepCalendar(by direction: Int) {
        if let next = calendarScale.step(calendarAnchor, by: direction) { calendarAnchor = next }
    }

    /// Everything the grid draws — the plan and the record — laid out together,
    /// so an overlap between them is resolved the way any other overlap is.
    var positionedEntries: [PositionedEntry] {
        let planned = scheduledBlocks.map(GridEntry.init(planned:))
        let tracked = trackedSessions.compactMap { GridEntry(tracked: $0, now: clock) }
        return CalendarLayout.position(planned + tracked, days: visibleDays)
    }

    /// All-day events, on every day they last.
    func allDayEvents(on day: Date) -> [BusyEvent] {
        let calendar = Calendar.current
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        return eventKit.events.filter {
            $0.isAllDay && $0.start < next && ($0.end > day || calendar.isDate($0.start, inSameDayAs: day))
        }
    }

    /// Tasks that land on `day` with no time of day — the all-day lane.
    func dueTasks(on day: Date) -> [TodoDetail] {
        let calendar = Calendar.current
        return dueInRange.filter { detail in
            guard let dueAt = detail.todo.dueAt else { return false }
            return calendar.isDate(dueAt, inSameDayAs: day)
        }
    }

    func busyEvents(on day: Date) -> [BusyEvent] {
        let calendar = Calendar.current
        return eventKit.events.filter {
            !$0.isAllDay && calendar.isDate($0.start, inSameDayAs: day)
        }
    }

    // MARK: - Block mutations

    /// Drops a task onto the grid. Duration comes from the estimate, falling
    /// back to the default; the caller has already snapped `start`.
    @discardableResult
    func schedule(todoID: String, at start: Date, duration: Int? = nil) -> String? {
        let blockID = UUID().uuidString
        let fallbackMinutes = Preferences.shared.defaultEstimateMinutes
        var created = false

        mutate("Schedule Task", affecting: [todoID]) { db in
            // The estimate is read inside the transaction, not from the
            // in-memory list — the observation may not have delivered this task
            // yet, and the AI in M3 will schedule tasks that are not on screen.
            guard var todo = try TodoRepository.fetch(db, id: todoID) else { return }
            let minutes = max(5, duration ?? todo.estimateMinutes ?? fallbackMinutes)

            // A task dropped onto the calendar is no longer untriaged.
            if todo.status == .inbox {
                todo.status = .todo
                try TodoRepository.update(db, todo)
            }
            try TodoRepository.insertBlock(db, TimeBlock(
                id: blockID,
                taskID: todoID,
                startAt: start,
                endAt: start.addingTimeInterval(TimeInterval(minutes * 60))
            ))
            created = true
        }

        guard created else { return nil }
        selectedBlockID = blockID
        return blockID
    }

    /// Move or resize. `interval` is already snapped and validated by the view.
    func setBlockInterval(_ blockID: String, to interval: DateInterval, actionName: String = "Move Block") {
        guard let taskID = taskID(forBlock: blockID) else { return }
        mutate(actionName, affecting: [taskID]) { db in
            guard var block = try TodoRepository.fetchBlock(db, id: blockID) else { return }
            block.startAt = interval.start
            block.endAt = interval.end
            try TodoRepository.updateBlock(db, block)
        }
    }

    /// Sets a block's length from its start, clamped so it stays inside the day.
    func setBlockDuration(_ blockID: String, minutes: Int) {
        guard let existing = block(withID: blockID) else { return }
        let endOfDay = Calendar.current.startOfDay(for: existing.startAt).addingTimeInterval(86_400)
        let end = min(
            existing.startAt.addingTimeInterval(TimeInterval(max(5, minutes) * 60)),
            endOfDay
        )
        setBlockInterval(
            blockID,
            to: DateInterval(start: existing.startAt, end: end),
            actionName: "Change Duration"
        )
    }

    func deleteBlock(_ blockID: String) {
        guard let taskID = taskID(forBlock: blockID) else { return }
        mutate("Unschedule Task", affecting: [taskID]) { db in
            try TodoRepository.deleteBlock(db, id: blockID)
        }
        if selectedBlockID == blockID { selectedBlockID = nil }
    }

    /// Prefers the in-memory copy, but falls back to the database — the
    /// observation may not have delivered yet when a block is created and
    /// immediately acted on.
    func block(withID blockID: String) -> TimeBlock? {
        if let known = scheduledBlocks.first(where: { $0.id == blockID }) {
            return known.block
        }
        return try? database.writer.read { db in
            try TodoRepository.fetchBlock(db, id: blockID)
        }
    }

    private func taskID(forBlock blockID: String) -> String? {
        block(withID: blockID)?.taskID
    }

    // MARK: - Conflicts

    /// Busy intervals a dragged block should avoid: real calendar events plus
    /// every other task block. Used to warn, never to block the drop — you are
    /// allowed to double-book yourself deliberately.
    func conflictIntervals(excluding blockID: String?) -> [DateInterval] {
        let others = scheduledBlocks
            .filter { $0.id != blockID && !$0.block.isAllDay }
            .map(\.interval)
        return FreeBusy.merge(others + eventKit.busyIntervals)
    }
}

private struct CalendarSnapshot: Equatable {
    var blocks: [ScheduledBlock]
    var sessions: [TrackedSession]
    var unscheduled: [TodoDetail]
    var due: [TodoDetail]
}

// MARK: - Apple Reminders

extension AppModel {

    /// Coalesced like the calendar publish: a burst of edits, or the burst of
    /// store-changed notifications our own writes cause, makes one pass.
    func scheduleRemindersSync() {
        guard remindersSync.isEnabled, !AppDatabase.isScratch else { return }
        remindersTask?.cancel()
        remindersTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await self?.syncReminders(asked: false)
        }
    }

    /// `asked` is whether you pressed something. A missing permission is worth
    /// a sheet when you just asked for a sync and nothing happened; on the
    /// automatic pass it is a modal on every launch about a thing the sheet
    /// cannot fix — Settings already shows the permission and links to it.
    /// Anything that went wrong *after* access was granted still speaks up
    /// either way, because that is news.
    func syncReminders(asked: Bool = true) async {
        guard !AppDatabase.isScratch else { return }
        await remindersSync.reconcile(.init(
            complete: { [weak self] ids in self?.completeFromReminders(ids) },
            capture: { [weak self] items in self?.captureFromReminders(items) ?? [] }
        ), asked: asked)
        guard let error = remindersSync.lastError else { return }
        guard asked || remindersSync.access == .authorized else { return }
        errorMessage = error
    }

    /// Ticks made in Reminders, as one undo step — so a tick on the phone you
    /// did not mean can be taken back here like any other.
    func completeFromReminders(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        mutate(ids.count == 1 ? "Complete in Reminders" : "Complete \(ids.count) in Reminders", affecting: ids, makingNext: true) { db in
            for id in ids { try TodoRepository.complete(db, id: id) }
        }
    }

    /// Reminders typed into the Cadence list, as new tasks — one undo step for
    /// the batch.
    ///
    /// Not through `createTodo`, which files a task into whatever list is on
    /// screen: something typed on a phone has nothing to do with the project
    /// the Mac happened to be showing. Untimed ones land in the inbox, since
    /// nobody has triaged them; one with a time is already on the calendar,
    /// and a task on the calendar is not untriaged.
    @discardableResult
    func captureFromReminders(_ items: [CapturedReminder]) -> [String] {
        guard !items.isEmpty else { return [] }
        let estimate = Preferences.shared.defaultEstimateMinutes
        let todos = items.map { item in
            Todo(
                title: item.title,
                notes: item.notes,
                status: item.scheduledAt == nil ? .inbox : .todo,
                priority: item.priority,
                dueAt: item.dueDay
            )
        }
        mutate(
            items.count == 1 ? "Add from Reminders" : "Add \(items.count) from Reminders",
            affecting: todos.map(\.id)
        ) { db in
            for (todo, item) in zip(todos, items) {
                _ = try TodoRepository.insert(db, todo, tagIDs: [])
                if let start = item.scheduledAt {
                    try TodoRepository.insertBlock(db, TimeBlock(
                        taskID: todo.id,
                        startAt: start,
                        endAt: start.addingTimeInterval(TimeInterval(estimate * 60))
                    ))
                }
            }
        }
        return todos.map(\.id)
    }
}
