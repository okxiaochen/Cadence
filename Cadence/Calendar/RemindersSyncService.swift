import EventKit
import Foundation
import GRDB
import Observation

/// Mirrors open tasks into a "Cadence" list in Apple Reminders, so they reach
/// the phone and the watch, and reads back exactly two things: a tick, and a
/// reminder typed into the list by hand.
///
/// Everything else goes one way, as with the calendar: the database is the
/// source of truth and a reconcile overwrites whatever was edited over there.
/// Ticks and new reminders are the exceptions because they are what you do on
/// a phone, and because neither can conflict with anything — a tick only ever
/// closes a task, and a reminder Cadence has never seen has no task to
/// disagree with. A date edited in Reminders would mean moving a block, which
/// is a different feature with a conflict model of its own.
///
/// A captured reminder is not deleted: it becomes the mirror of the task it
/// made, so the person who typed it sees it stay where they put it.
@MainActor
@Observable
final class RemindersSyncService {

    static let defaultListTitle = "Cadence"

    let listTitle: String
    private let store: EKEventStore
    private let database: AppDatabase
    private let defaults: UserDefaults
    private let system: System

    /// What macOS is asked about permission, so a test can answer for it.
    struct System {
        var status: () -> EKAuthorizationStatus
        var request: () async throws -> Bool
    }

    private(set) var access: EventKitService.Access = .unknown
    private(set) var lastError: String?
    private(set) var lastSyncedAt: Date?

    private var isSyncing = false
    private var syncAgain = false

    /// `listTitle` and `defaults` are for the live test, which must not
    /// touch the real list or the real record of what was published.
    init(
        store: EKEventStore,
        database: AppDatabase,
        listTitle: String = RemindersSyncService.defaultListTitle,
        defaults: UserDefaults = .standard,
        system: System? = nil
    ) {
        self.store = store
        self.database = database
        self.listTitle = listTitle
        self.defaults = defaults
        self.system = system ?? System(
            status: { EKEventStore.authorizationStatus(for: .reminder) },
            request: { try await store.requestFullAccessToReminders() }
        )
        self.isEnabled = defaults.bool(forKey: Key.enabled)
        self.managedListID = defaults.string(forKey: Key.listID)
        self.publishedOpen = Set(defaults.stringArray(forKey: Key.publishedOpen) ?? [])
        self.knownItems = (defaults.dictionary(forKey: Key.knownItems) as? [String: String]) ?? [:]
        refreshAuthorization()
    }

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Key.enabled)
            // A stale record of what was left unticked would read every tick
            // made while syncing was off as a completion, on switching back on.
            if !isEnabled { publishedOpen = [] }
        }
    }

    private(set) var managedListID: String? {
        didSet { defaults.set(managedListID, forKey: Key.listID) }
    }

    /// Tasks whose reminder the last push left unticked. See
    /// `ReminderMirror.completedElsewhere` for why this has to be remembered.
    private var publishedOpen: Set<String> {
        didSet { defaults.set(Array(publishedOpen), forKey: Key.publishedOpen) }
    }

    /// Reminder identifier → task, a fallback for a reminder whose URL did not
    /// survive the trip through a sync account. Without it such a reminder
    /// would be removed and recreated on every pass, and each pass's writes
    /// would trigger the next.
    private var knownItems: [String: String] {
        didSet { defaults.set(knownItems, forKey: Key.knownItems) }
    }

    private enum Key {
        static let enabled = "remindersSyncEnabled"
        static let listID = "remindersManagedListID"
        static let publishedOpen = "remindersPublishedOpen"
        static let knownItems = "remindersKnownItems"
    }

    // MARK: - Access

    func refreshAuthorization() {
        switch system.status() {
        case .fullAccess: access = .authorized
        case .denied, .restricted, .writeOnly: access = .denied
        default:
            // The status is read once per process and does not follow a grant
            // made in it: straight after allowing access, it still answers
            // "not determined". Believing that would fail the very first sync
            // with "needs access" right after the user gave it.
            if access != .authorized { access = .unknown }
        }
    }

    func requestAccess() async {
        do {
            let granted = try await system.request()
            access = granted ? .authorized : .denied
        } catch {
            access = .denied
        }
        if access == .authorized { store.refreshSourcesIfNecessary() }
    }

    // MARK: - List

    private func ensureList() throws -> EKCalendar {
        if let id = managedListID, let existing = store.calendar(withIdentifier: id) {
            return existing
        }
        if let found = store.calendars(for: .reminder).first(where: { $0.title == listTitle }) {
            managedListID = found.calendarIdentifier
            return found
        }

        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = listTitle
        // Unlike the calendar, which prefers a local source, this wants the
        // account the user's other lists live in: a list that stays on this
        // Mac never reaches the phone, which is the reason to have it.
        list.source = store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first { $0.sourceType == .calDAV }
            ?? store.sources.first { $0.sourceType == .local }
        guard list.source != nil else { throw SyncError.noSource }

        try store.saveCalendar(list, commit: true)
        managedListID = list.calendarIdentifier
        return list
    }

    func removeManagedList() throws {
        defer {
            managedListID = nil
            publishedOpen = []
            knownItems = [:]
        }
        guard let id = managedListID, let list = store.calendar(withIdentifier: id) else { return }
        try store.removeCalendar(list, commit: true)
    }

    // MARK: - Reconcile

    struct Report: Equatable {
        var created = 0
        var updated = 0
        var deleted = 0
        var completedHere = 0
        var captured = 0

        var isEmpty: Bool {
            created == 0 && updated == 0 && deleted == 0 && completedHere == 0 && captured == 0
        }
    }

    /// What a pass needs the app to do to the database. Both go through
    /// `AppModel`, so each batch is an undo step like any other, and both must
    /// have written by the time they return: the push that follows reads the
    /// database again.
    struct Handlers {
        /// Completes these tasks.
        var complete: ([String]) -> Void
        /// Creates a task for each, returning their ids in the same order.
        var capture: ([CapturedReminder]) -> [String]
    }

    /// Reads ticks and new reminders back, then makes the list match the
    /// database.
    ///
    /// `asked` is whether somebody pressed something. Syncing can be switched
    /// on with no permission behind it — macOS forgets a grant now and then,
    /// and the switch is ours — and then the press is the moment to ask for it
    /// again. An automatic pass never asks: a permission window out of nowhere
    /// is one people refuse.
    @discardableResult
    func reconcile(_ handlers: Handlers, asked: Bool = false, now: Date = Date()) async -> Report {
        guard isEnabled else { return Report() }
        // A database that failed to open falls back to an empty one in
        // memory. Mirroring that would clear the list on the phone too.
        guard database.writer is DatabasePool else { return Report() }
        refreshAuthorization()
        if asked, access == .unknown { await requestAccess() }
        guard access == .authorized else {
            lastError = "macOS is not letting Cadence into Reminders. Allow it in "
                + "System Settings › Privacy & Security › Reminders, then sync again."
            return Report()
        }
        // The fetch suspends, and two passes interleaving across it would both
        // create the same missing reminder.
        guard !isSyncing else {
            syncAgain = true
            return Report()
        }
        isSyncing = true
        defer { isSyncing = false }

        var report = Report()
        repeat {
            syncAgain = false
            do {
                report = try await pass(handlers, now: now)
                lastError = nil
                lastSyncedAt = Date()
            } catch {
                lastError = error.localizedDescription
                return report
            }
        } while syncAgain
        return report
    }

    private func pass(_ handlers: Handlers, now: Date) async throws -> Report {
        let list = try ensureList()
        let reminders = await fetchReminders(in: list)
        var report = Report()

        // Which task each reminder belongs to. Ours carry the task's link;
        // one without it was typed into the list by hand.
        var byTask: [String: EKReminder] = [:]
        var duplicates: [EKReminder] = []
        var typed: [EKReminder] = []
        for reminder in reminders {
            let id = ReminderMirror.taskID(from: reminder.url)
                ?? knownItems[reminder.calendarItemIdentifier]
            guard let id else {
                typed.append(reminder)
                continue
            }
            if byTask[id] == nil { byTask[id] = reminder } else { duplicates.append(reminder) }
        }

        // 1. Ticks made over there.
        let openIDs = try await database.writer.read { db in
            try Set(String.fetchAll(db, sql: "SELECT id FROM task WHERE status IN ('inbox', 'todo', 'doing')"))
        }
        let ticked = ReminderMirror.completedElsewhere(
            reminders: byTask.map { ($0.key, $0.value.isCompleted) },
            openTaskIDs: openIDs,
            publishedOpen: publishedOpen
        )
        if !ticked.isEmpty {
            handlers.complete(ticked)
            report.completedHere = ticked.count
        }

        // 2. Reminders typed into the list. Each becomes a task, and the
        // reminder becomes that task's mirror — the push below gives it the
        // link. One already ticked is left alone: it was done before Cadence
        // saw it, and a finished task nobody asked for is clutter.
        let captures = typed.compactMap { reminder -> (EKReminder, CapturedReminder)? in
            guard !reminder.isCompleted,
                  let captured = ReminderMirror.captured(
                      title: reminder.title,
                      notes: reminder.notes,
                      due: reminder.dueDateComponents,
                      priority: reminder.priority
                  )
            else { return nil }
            return (reminder, captured)
        }
        if !captures.isEmpty {
            let ids = handlers.capture(captures.map(\.1))
            for ((reminder, _), id) in zip(captures, ids) {
                byTask[id] = reminder
            }
            report.captured = min(ids.count, captures.count)
        }

        // 3. The list made to match the database.
        let wanted = try await database.writer.read { db in try Self.mirroredTasks(db, now: now) }
        var nowOpen = Set<String>()
        var items: [String: String] = [:]
        var changed = false
        var fresh: [(String, EKReminder)] = []

        for item in wanted {
            let content = ReminderMirror.content(for: item.todo, project: item.project, block: item.block)
            if !content.isCompleted { nowOpen.insert(item.todo.id) }

            if let reminder = byTask.removeValue(forKey: item.todo.id) {
                if apply(content, to: reminder) {
                    try store.save(reminder, commit: false)
                    report.updated += 1
                    changed = true
                }
                items[reminder.calendarItemIdentifier] = item.todo.id
            } else {
                let reminder = EKReminder(eventStore: store)
                reminder.calendar = list
                _ = apply(content, to: reminder)
                try store.save(reminder, commit: false)
                fresh.append((item.todo.id, reminder))
                report.created += 1
                changed = true
            }
        }

        // Ours, for a task that is gone, cancelled or long finished.
        for orphan in Array(byTask.values) + duplicates {
            try store.remove(orphan, commit: false)
            report.deleted += 1
            changed = true
        }

        if changed { try store.commit() }

        // Identifiers are only final once committed.
        for (taskID, reminder) in fresh { items[reminder.calendarItemIdentifier] = taskID }
        if items != knownItems { knownItems = items }
        if nowOpen != publishedOpen { publishedOpen = nowOpen }
        return report
    }

    struct MirroredTask: Sendable {
        var todo: Todo
        var project: Project?
        var block: TimeBlock?
    }

    /// Every open task, and those finished in the last few days.
    nonisolated static func mirroredTasks(_ db: Database, now: Date = Date()) throws -> [MirroredTask] {
        let since = now.addingTimeInterval(-Double(ReminderMirror.completedKeptDays) * 86_400)
        let todos = try Todo.fetchAll(
            db,
            sql: """
                SELECT * FROM task
                WHERE status IN ('inbox', 'todo', 'doing')
                   OR (status = 'done' AND completedAt >= ?)
                ORDER BY sortOrder
                """,
            arguments: [since]
        )
        let projects = Dictionary(
            try Project.fetchAll(db).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let blocks = Dictionary(
            try TimeBlock.fetchAll(db).map { ($0.taskID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return todos.map { todo in
            MirroredTask(
                todo: todo,
                project: todo.projectID.flatMap { projects[$0] },
                block: blocks[todo.id]
            )
        }
    }

    /// True when something changed, so an unchanged reminder is never saved —
    /// each save fires a store-changed notification, which syncs again.
    private func apply(_ content: ReminderContent, to reminder: EKReminder) -> Bool {
        var changed = false
        if reminder.title != content.title { reminder.title = content.title; changed = true }
        if (reminder.notes ?? "") != content.notes { reminder.notes = content.notes; changed = true }
        if reminder.url != content.url { reminder.url = content.url; changed = true }
        if reminder.priority != content.priority { reminder.priority = content.priority; changed = true }
        if !ReminderMirror.sameDue(reminder.dueDateComponents, content.due) {
            reminder.dueDateComponents = content.due
            changed = true
        }
        if reminder.isCompleted != content.isCompleted {
            reminder.isCompleted = content.isCompleted
            changed = true
        }
        return changed
    }

    private func fetchReminders(in list: EKCalendar) async -> [EKReminder] {
        let predicate = store.predicateForReminders(in: [list])
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders ?? [])
            }
        }
    }

    enum SyncError: LocalizedError {
        case noSource

        var errorDescription: String? {
            "No account was found to create the Cadence list in Reminders."
        }
    }
}
