import XCTest
import GRDB
@testable import Cadence

/// The decisions behind mirroring to Apple Reminders. EventKit itself needs a
/// permission prompt and a real account, so what is tested here is everything
/// that decides what to write and what to read back.
@MainActor
final class ReminderMirrorTests: XCTestCase {

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: - Identity

    func testTheLinkRoundTripsToTheTask() {
        let id = UUID().uuidString
        XCTAssertEqual(ReminderMirror.taskID(from: ReminderMirror.url(for: id)), id)
    }

    func testAReminderTypedByHandBelongsToNoTask() {
        XCTAssertNil(ReminderMirror.taskID(from: nil))
        XCTAssertNil(ReminderMirror.taskID(from: URL(string: "https://example.com")))
        XCTAssertNil(ReminderMirror.taskID(from: URL(string: "cadence://add?text=x")))
    }

    // MARK: - Content

    func testAScheduledTaskIsDueAtItsBlock() {
        let todo = Todo(title: "Write", dueAt: date(11))
        let block = TimeBlock(taskID: todo.id, startAt: date(11, 14, 30), endAt: date(11, 15, 30))
        let content = ReminderMirror.content(for: todo, project: nil, block: block, calendar: utc)
        XCTAssertEqual(content.due?.hour, 14)
        XCTAssertEqual(content.due?.minute, 30)
        XCTAssertEqual(content.due?.day, 11)
    }

    func testADatedTaskIsDueOnTheDayWithNoTime() {
        let todo = Todo(title: "Write", dueAt: date(12))
        let content = ReminderMirror.content(for: todo, project: nil, block: nil, calendar: utc)
        XCTAssertEqual(content.due?.day, 12)
        XCTAssertNil(content.due?.hour)
    }

    func testAnUndatedTaskHasNoDueDate() {
        let content = ReminderMirror.content(for: Todo(title: "Someday"), project: nil, block: nil, calendar: utc)
        XCTAssertNil(content.due)
    }

    func testContentCarriesProjectPriorityAndCompletion() {
        let project = Project(name: "Cadence")
        var todo = Todo(title: "Ship", notes: "the thing", priority: .high, projectID: project.id)
        todo.status = .done
        let content = ReminderMirror.content(for: todo, project: project, block: nil, calendar: utc)
        XCTAssertEqual(content.priority, 1)
        XCTAssertTrue(content.isCompleted)
        XCTAssertTrue(content.notes.hasPrefix("Project: Cadence\nthe thing\n"))
        XCTAssertTrue(content.notes.hasSuffix(ReminderMirror.footer))
    }

    /// EventKit returns components with a calendar and time zone filled in.
    /// Calling that a change would save every reminder on every pass, and each
    /// save triggers another pass.
    func testDueComparisonIgnoresWhatEventKitAddsBack() {
        let ours = DateComponents(year: 2026, month: 12, day: 11, hour: 9, minute: 0)
        var theirs = ours
        theirs.calendar = utc
        theirs.timeZone = TimeZone(identifier: "Asia/Shanghai")
        XCTAssertTrue(ReminderMirror.sameDue(ours, theirs))

        var moved = ours
        moved.hour = 10
        XCTAssertFalse(ReminderMirror.sameDue(ours, moved))
        XCTAssertFalse(ReminderMirror.sameDue(ours, nil))
        XCTAssertFalse(ReminderMirror.sameDue(
            DateComponents(year: 2026, month: 12, day: 11), ours
        ))
    }

    // MARK: - Reading ticks back

    func testATickOverThereCompletesAnOpenTask() {
        let ticked = ReminderMirror.completedElsewhere(
            reminders: [("a", true), ("b", false)],
            openTaskIDs: ["a", "b"],
            publishedOpen: ["a", "b"]
        )
        XCTAssertEqual(ticked, ["a"])
    }

    /// Done here, published ticked, then reopened here: the reminder is still
    /// ticked, but the change is Cadence's and must not be read back.
    func testReopeningHereIsNotReadAsATickThere() {
        let ticked = ReminderMirror.completedElsewhere(
            reminders: [("a", true)],
            openTaskIDs: ["a"],
            publishedOpen: []
        )
        XCTAssertTrue(ticked.isEmpty)
    }

    func testATickOnATaskAlreadyClosedHereChangesNothing() {
        let ticked = ReminderMirror.completedElsewhere(
            reminders: [("a", true)],
            openTaskIDs: [],
            publishedOpen: ["a"]
        )
        XCTAssertTrue(ticked.isEmpty)
    }

    // MARK: - Capturing typed reminders

    func testATypedReminderWithATimeIsScheduled() {
        let captured = ReminderMirror.captured(
            title: "  Call the bank ",
            notes: nil,
            due: DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 15),
            priority: 1,
            calendar: utc
        )
        XCTAssertEqual(captured?.title, "Call the bank")
        XCTAssertEqual(captured?.scheduledAt, date(14, 9, 15))
        XCTAssertNil(captured?.dueDay)
        XCTAssertEqual(captured?.priority, .high)
    }

    func testATypedReminderWithADayOnlyIsDatedNotScheduled() {
        let captured = ReminderMirror.captured(
            title: "Milk", notes: "oat", due: DateComponents(year: 2026, month: 12, day: 14),
            priority: 0, calendar: utc
        )
        XCTAssertEqual(captured?.dueDay, date(14))
        XCTAssertNil(captured?.scheduledAt)
        XCTAssertEqual(captured?.notes, "oat")
        XCTAssertEqual(captured?.priority, Priority.none)
    }

    func testAnEmptyReminderIsNotCaptured() {
        XCTAssertNil(ReminderMirror.captured(title: "  ", notes: nil, due: nil, priority: 0))
        XCTAssertNil(ReminderMirror.captured(title: nil, notes: "x", due: nil, priority: 0))
    }

    /// Whatever a captured task is pushed back as must be what the reminder
    /// already says, or capturing it would rewrite the thing just typed.
    func testACapturedTimeRoundTripsUnchanged() {
        let due = DateComponents(year: 2026, month: 12, day: 14, hour: 16, minute: 45)
        let captured = ReminderMirror.captured(title: "x", notes: nil, due: due, priority: 0, calendar: utc)!
        let todo = Todo(title: "x")
        let block = TimeBlock(taskID: todo.id, startAt: captured.scheduledAt!, endAt: captured.scheduledAt!.addingTimeInterval(1800))
        let pushed = ReminderMirror.content(for: todo, project: nil, block: block, calendar: utc).due
        XCTAssertTrue(ReminderMirror.sameDue(due, pushed))
    }

    func testPriorityRoundTrips() {
        for priority in Priority.allCases {
            XCTAssertEqual(ReminderMirror.priority(fromEventKit: ReminderMirror.priority(priority)), priority)
        }
    }

    func testCapturedRemindersBecomeTasksInOneUndoStep() throws {
        let database = try AppDatabase.inMemory()
        let model = AppModel(database: database)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo

        undo.beginUndoGrouping()
        let ids = model.captureFromReminders([
            CapturedReminder(title: "Untimed", notes: "", priority: .none, dueDay: date(14), scheduledAt: nil),
            CapturedReminder(title: "Timed", notes: "n", priority: .low, dueDay: nil, scheduledAt: date(14, 9)),
        ])
        undo.endUndoGrouping()
        XCTAssertEqual(ids.count, 2)

        let (untimed, timed, block) = try database.writer.read { db in
            (try TodoRepository.fetch(db, id: ids[0]),
             try TodoRepository.fetch(db, id: ids[1]),
             try TimeBlock.filter(Column("taskID") == ids[1]).fetchOne(db))
        }
        XCTAssertEqual(untimed?.status, .inbox)
        XCTAssertEqual(untimed?.dueAt, date(14))
        XCTAssertEqual(timed?.status, .todo)
        XCTAssertEqual(block?.startAt, date(14, 9))

        undo.undo()
        let remaining = try database.writer.read { db in try Todo.fetchCount(db) }
        XCTAssertEqual(remaining, 0)
    }

    // MARK: - What is mirrored

    func testOpenAndRecentlyFinishedTasksAreMirrored() throws {
        let database = try AppDatabase.inMemory()
        let now = date(11, 12)
        let open = Todo(title: "Open")
        var recent = Todo(title: "Recent")
        recent.status = .done
        recent.completedAt = date(9)
        var old = Todo(title: "Old")
        old.status = .done
        old.completedAt = date(1)
        var cancelled = Todo(title: "Cancelled")
        cancelled.status = .cancelled
        cancelled.completedAt = date(11)
        let inbox = Todo(title: "Inbox", status: .inbox)

        try database.writer.write { db in
            for todo in [open, recent, old, cancelled, inbox] { try todo.insert(db) }
            try TimeBlock(taskID: open.id, startAt: date(12, 9), endAt: date(12, 10)).insert(db)
        }

        let mirrored = try database.writer.read { db in
            try RemindersSyncService.mirroredTasks(db, now: now)
        }
        XCTAssertEqual(Set(mirrored.map(\.todo.title)), ["Open", "Recent", "Inbox"])
        XCTAssertNotNil(mirrored.first { $0.todo.id == open.id }?.block)
    }

    // MARK: - Applying ticks

    func testTicksFromRemindersAreOneUndoStepAndCompleteChildren() throws {
        let database = try AppDatabase.inMemory()
        let model = AppModel(database: database)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo

        let parent = Todo(title: "Parent")
        let child = Todo(title: "Child", parentID: parent.id)
        try database.writer.write { db in
            try parent.insert(db)
            try child.insert(db)
        }

        undo.beginUndoGrouping()
        model.completeFromReminders([parent.id])
        undo.endUndoGrouping()

        func status(_ id: String) throws -> TodoStatus? {
            try database.writer.read { db in try TodoRepository.fetch(db, id: id)?.status }
        }
        XCTAssertEqual(try status(parent.id), .done)
        XCTAssertEqual(try status(child.id), .done)

        undo.undo()
        XCTAssertEqual(try status(parent.id), .todo)
        XCTAssertEqual(try status(child.id), .todo)
    }
}
