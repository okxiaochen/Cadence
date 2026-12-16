import EventKit
import XCTest
import GRDB
@testable import Cadence

/// The Reminders mirror against the real EventKit store: a throwaway list in
/// the default Reminders account and a throwaway database on disk, so neither
/// the real "Cadence" list nor the real tasks are touched.
///
/// Skipped unless `CADENCE_LIVE_REMINDERS=1`, because it needs Reminders
/// access for the test host and briefly puts a list in the user's account:
///
///     TEST_RUNNER_CADENCE_LIVE_REMINDERS=1 xcodebuild test \
///         -only-testing:CadenceTests/LiveRemindersTests …
///
/// What only this can show: that the link survives a save and a fresh read
/// (if it did not, every pass would rewrite every reminder, and each rewrite
/// would trigger the next pass), that EventKit's due components compare equal
/// to ours, and that a second pass does nothing.
@MainActor
final class LiveRemindersTests: XCTestCase {

    private var folder: URL!
    private var database: AppDatabase!
    private var model: AppModel!
    private var sync: RemindersSyncService!
    private var defaults: UserDefaults!
    private var suiteName: String!

    private let calendar = Calendar.current

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["CADENCE_LIVE_REMINDERS"] == "1" else {
            throw XCTSkip("Set CADENCE_LIVE_REMINDERS=1 to run against real Reminders.")
        }
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-live-reminders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        database = try AppDatabase(DatabasePool(
            path: folder.appendingPathComponent("test.sqlite").path, configuration: config
        ))
        model = AppModel(database: database)

        suiteName = "cadence.live-reminders.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        sync = RemindersSyncService(
            store: EKEventStore(),
            database: database,
            listTitle: "Cadence Live Test \(UUID().uuidString.prefix(8))",
            defaults: defaults
        )
        await sync.requestAccess()
        guard sync.access == .authorized else {
            throw XCTSkip("Reminders access was not granted to the test host.")
        }
        sync.isEnabled = true
    }

    override func tearDown() async throws {
        if let sync {
            XCTAssertNoThrow(try sync.removeManagedList())
            let leftovers = EKEventStore().calendars(for: .reminder).filter { $0.title.hasPrefix("Cadence Live Test") }
            XCTAssertTrue(leftovers.isEmpty, "test lists left in Reminders: \(leftovers.map(\.title))")
        }
        if let suiteName { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        // Connections closed before the file goes, or SQLite complains about a
        // database deleted out from under it.
        sync = nil
        model = nil
        try? (database?.writer as? DatabasePool)?.close()
        database = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - Helpers

    private var handlers: RemindersSyncService.Handlers {
        .init(
            complete: { [model] ids in model!.completeFromReminders(ids) },
            capture: { [model] items in model!.captureFromReminders(items) }
        )
    }

    private func reconcile() async -> RemindersSyncService.Report {
        let report = await sync.reconcile(handlers)
        XCTAssertNil(sync.lastError)
        return report
    }

    /// The list as somebody else sees it — a separate store, so nothing
    /// cached in the service's own objects can make the test pass.
    private func readBack() async throws -> (EKEventStore, [EKReminder]) {
        let store = EKEventStore()
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == sync.listTitle })
        let predicate = store.predicateForReminders(in: [list])
        let reminders = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
        }
        return (store, reminders)
    }

    private func reminder(for taskID: String, in reminders: [EKReminder]) -> EKReminder? {
        reminders.first { ReminderMirror.taskID(from: $0.url) == taskID }
    }

    private func status(_ id: String) throws -> TodoStatus? {
        try database.writer.read { db in try TodoRepository.fetch(db, id: id)?.status }
    }

    // MARK: - The whole round trip

    func testRoundTrip() async throws {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        let twoPM = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: tomorrow)!

        // Tasks: dated, scheduled, done today, cancelled.
        let dated = Todo(title: "Dated", priority: .medium, dueAt: tomorrow)
        let scheduled = Todo(title: "Scheduled")
        let done = Todo(title: "Done", status: .done)
        let cancelled = Todo(title: "Cancelled", status: .cancelled)
        try await database.writer.write { db in
            for todo in [dated, scheduled, done, cancelled] { _ = try TodoRepository.insert(db, todo) }
            for todo in [done, cancelled] {
                try TodoRepository.setStatus(db, id: todo.id, status: todo.status)
            }
            try TodoRepository.insertBlock(db, TimeBlock(
                taskID: scheduled.id, startAt: twoPM, endAt: twoPM.addingTimeInterval(3600)
            ))
        }

        // 1. Published.
        var report = await reconcile()
        XCTAssertEqual(report.created, 3, "open, scheduled and recently done; not cancelled")

        var (store, reminders) = try await readBack()
        XCTAssertEqual(reminders.count, 3)
        let datedReminder = try XCTUnwrap(reminder(for: dated.id, in: reminders), "the link did not survive a save")
        XCTAssertEqual(datedReminder.title, "Dated")
        XCTAssertEqual(datedReminder.priority, 5)
        XCTAssertNil(datedReminder.dueDateComponents?.hour)
        let scheduledReminder = try XCTUnwrap(reminder(for: scheduled.id, in: reminders))
        XCTAssertEqual(scheduledReminder.dueDateComponents?.hour, 14)
        XCTAssertEqual(reminder(for: done.id, in: reminders)?.isCompleted, true)

        // 2. Nothing changed, so nothing is written — the loop guard.
        report = await reconcile()
        XCTAssertTrue(report.isEmpty, "second pass rewrote something: \(report)")

        // 3. Ticked on the "phone".
        datedReminder.isCompleted = true
        try store.save(datedReminder, commit: true)
        report = await reconcile()
        XCTAssertEqual(report.completedHere, 1)
        XCTAssertEqual(try status(dated.id), .done)
        report = await reconcile()
        XCTAssertTrue(report.isEmpty, "\(report)")

        // 4. Reopened here: the tick is Cadence's to undo, not read back again.
        model.setStatus(.todo, for: [dated.id])
        report = await reconcile()
        XCTAssertEqual(report.completedHere, 0)
        XCTAssertEqual(report.updated, 1)
        XCTAssertEqual(try status(dated.id), .todo)
        (store, reminders) = try await readBack()
        XCTAssertEqual(reminder(for: dated.id, in: reminders)?.isCompleted, false)

        // 5. Typed into the list by hand: two to capture, one already ticked
        // to leave alone.
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == sync.listTitle })
        func typed(_ title: String, due: DateComponents?, completed: Bool = false) throws {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = title
            reminder.dueDateComponents = due
            reminder.isCompleted = completed
            try store.save(reminder, commit: true)
        }
        var nine = calendar.dateComponents([.year, .month, .day], from: tomorrow)
        nine.hour = 9
        nine.minute = 30
        try typed("Typed with time", due: nine)
        try typed("Typed undated", due: nil)
        try typed("Typed and ticked", due: nil, completed: true)

        report = await reconcile()
        XCTAssertEqual(report.captured, 2)
        let captured = try await database.writer.read { db in
            try Todo.filter(Column("title").like("Typed%")).fetchAll(db)
        }
        XCTAssertEqual(Set(captured.map(\.title)), ["Typed with time", "Typed undated"])
        let timed = try XCTUnwrap(captured.first { $0.title == "Typed with time" })
        let block = try await database.writer.read { db in
            try TimeBlock.filter(Column("taskID") == timed.id).fetchOne(db)
        }
        XCTAssertEqual(block?.startAt, calendar.date(from: nine))
        XCTAssertEqual(captured.first { $0.title == "Typed undated" }?.status, .inbox)

        (store, reminders) = try await readBack()
        XCTAssertEqual(reminders.count, 6, "captured reminders become mirrors, not duplicates")
        XCTAssertNotNil(reminder(for: timed.id, in: reminders))
        XCTAssertEqual(
            reminders.first { $0.title == "Typed and ticked" }.map { ReminderMirror.taskID(from: $0.url) } ?? "missing",
            nil,
            "a ticked hand-typed reminder is left alone"
        )
        report = await reconcile()
        XCTAssertTrue(report.isEmpty, "\(report)")

        // 6. Deleted here, removed there.
        model.delete(ids: [scheduled.id])
        report = await reconcile()
        XCTAssertEqual(report.deleted, 1)

        // 7. After the account has had a moment to sync, the links are still
        // there and a pass still does nothing.
        try await Task.sleep(nanoseconds: 15_000_000_000)
        (store, reminders) = try await readBack()
        XCTAssertEqual(reminders.filter { $0.url != nil }.count, 4)
        report = await reconcile()
        XCTAssertTrue(report.isEmpty, "\(report)")
    }
}
