import XCTest
@testable import Cadence

/// What the weekly review holds, and under which of its headings.
final class WeekReviewTests: XCTestCase {
    private var database: AppDatabase!
    private var calendar = Calendar(identifier: .gregorian)
    /// A Friday, at three in the afternoon.
    private var now: Date!

    override func setUp() async throws {
        database = try AppDatabase.inMemory()
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 15))!
    }

    private func day(_ offset: Int, hour: Int = 0) -> Date {
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
        return calendar.date(byAdding: .hour, value: hour, to: day)!
    }

    @discardableResult
    private func add(
        _ title: String, _ status: TodoStatus = .todo, due: Date? = nil, done: Date? = nil,
        deferred: Date? = nil, touched: Date? = nil, parent: Todo? = nil, project: Project? = nil
    ) throws -> Todo {
        var todo = Todo(title: title, status: status)
        todo.dueAt = due
        todo.completedAt = done
        todo.deferAt = deferred
        todo.parentID = parent?.id
        todo.projectID = project?.id
        todo.updatedAt = touched ?? now
        let made = todo
        try database.writer.write { db in try made.insert(db) }
        return made
    }

    private func review(at moment: Date? = nil) throws -> [String: [String]] {
        let query = TodoQuery(selection: .smart(.review))
        let rows = try database.writer.read { db in
            try TodoRepository.fetchDetails(db, query: query, now: moment ?? now, calendar: calendar)
        }
        let sections = TodoGrouper.sections(rows: rows, query: query, now: moment ?? now, calendar: calendar)
        return Dictionary(uniqueKeysWithValues: sections.filter { !$0.items.isEmpty }.map { ($0.title, $0.items.map(\.todo.title)) })
    }

    private func undecided(at moment: Date) throws -> Int {
        try database.writer.read { db in
            try TodoRepository.counts(db, now: moment, calendar: calendar)[.review] ?? 0
        }
    }

    func testEverythingIsUnderTheHeadingItBelongsTo() throws {
        let work = Project(name: "Work")
        try database.writer.write { db in try work.insert(db) }
        try add("Finished today", .done, done: day(0, hour: 9))
        try add("Finished for work", .done, done: day(-3), project: work)
        try add("Finished six days ago", .done, done: day(-6))
        try add("Finished a week ago", .done, done: day(-7, hour: 23))
        try add("Given up", .cancelled, done: day(-1))
        try add("Later still", due: day(-1))
        try add("Late", due: day(-9))
        try add("Late but put off", due: day(-2), deferred: day(3))
        try add("Quiet", touched: day(-20))
        try add("Quiet and put off", deferred: day(3), touched: day(-20))
        try add("Undated and recent", touched: day(-3))
        try add("Today's", due: day(0))
        try add("In a week", due: day(7))
        try add("In eight days", due: day(8))

        XCTAssertEqual(try review(), [
            "Done in the Last 7 Days": ["Finished for work", "Finished today", "Finished six days ago"],
            "Past Due": ["Late", "Later still"],
            "Stalled": ["Quiet"],
            "Today": ["Today's"],
            DayBucket.day(day(7)).title(now: now, calendar: calendar): ["In a week"],
        ])
    }

    func testAStepFinishedUnderSomethingOpenIsSaidOnItsOwn() async throws {
        let home = Project(name: "Home")
        try await database.writer.write { db in try home.insert(db) }
        let parent = try add("Move house", due: day(2), project: home)
        try add("Book the van", .done, done: day(-1), parent: parent)
        try add("Pack", parent: parent)
        let whole = try add("Taxes", .done, done: day(-1))
        try add("Find the receipts", .done, done: day(-2), parent: whole)

        let query = TodoQuery(selection: .smart(.review))
        let (now, calendar) = (self.now!, self.calendar)
        let rows = try await database.writer.read { db in
            try TodoRepository.fetchDetails(db, query: query, now: now, calendar: calendar)
        }
        let sections = TodoGrouper.sections(rows: rows, query: query, now: now, calendar: calendar)
        let done = try XCTUnwrap(sections.first)
        XCTAssertEqual(Set(done.items.map(\.todo.title)), ["Book the van", "Taxes"], "a step of something finished is part of it")
        XCTAssertEqual(done.items.first { $0.todo.title == "Book the van" }?.parentTitle, "Move house")
        XCTAssertEqual(done.items.first { $0.todo.title == "Book the van" }?.project?.name, "Home")
        let ahead = try XCTUnwrap(sections.first { $0.date == day(2) }?.items.first)
        XCTAssertEqual(ahead.children.map(\.todo.title), ["Pack"])
    }

    func testTheCountIsWhatWantsDecidingAndOnlyWhenItIsTimeTo() throws {
        let late = try add("Late", due: day(-9))
        try add("A late step of it", due: day(-8), parent: late)
        let fine = try add("Not late", due: day(2))
        try add("A late step of something else", due: day(-1), parent: fine)
        try add("Quiet", touched: day(-20))
        try add("Done", .done, done: day(-1))

        let shown = try review()
        XCTAssertEqual(shown["Past Due"], ["Late", "A late step of something else"])
        XCTAssertEqual(try undecided(at: now), 3, "the same ones the two headings have")
        XCTAssertEqual(try undecided(at: day(2, hour: 9)), 3, "Sunday")
        XCTAssertEqual(try undecided(at: day(3, hour: 9)), 0, "Monday")
        XCTAssertEqual(try undecided(at: day(-1, hour: 9)), 0, "Thursday")
    }

    /// An old note on it used to hide a later edit.
    func testEditingSomethingIsSomethingHappeningToIt() throws {
        let todo = try add("Chipping away", touched: day(-1))
        try database.writer.write { db in
            try ProgressRepository.addNote(db, taskID: todo.id, text: "Began", at: day(-40))
        }
        XCTAssertNil(try review()["Stalled"])
    }

    @MainActor
    func testKeepingOneStopsItBeingAskedAboutAndCanBeUndone() async throws {
        let long = Date().addingTimeInterval(-30 * 86_400)
        let todo = try add("Quiet", touched: long)
        let model = AppModel(database: database)
        model.undoManager = UndoManager()
        func stalled() throws -> Int {
            try database.writer.read { db in try TodoRepository.fetchDetails(db, query: TodoQuery(selection: .smart(.stalled))).count }
        }
        XCTAssertEqual(try stalled(), 1)
        model.keep(ids: [todo.id])
        XCTAssertEqual(try stalled(), 0)
        model.undoManager?.undo()
        XCTAssertEqual(try stalled(), 1)
    }
}
