import XCTest
import GRDB
@testable import Cadence

/// Where a task lands when you type it somewhere.
///
/// There are two lists on screen at once — the window's and the menu bar's —
/// and `createTodo` used to read the context off `query` whichever one you had
/// typed into. A task added from the menu bar while the window sat on a
/// project got that project and no date, so it appeared in neither place: not
/// in the agenda, which needs a date, and not in the list you were looking at.
@MainActor
final class CaptureContextTests: XCTestCase {

    private var database: AppDatabase!
    private var model: AppModel!

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour))!
    }

    override func setUp() async throws {
        database = try AppDatabase.inMemory()
        model = AppModel(database: database)
    }

    override func tearDown() async throws {
        model = nil
        database = nil
    }

    private func todo(_ id: String?) throws -> Todo? {
        guard let id else { return nil }
        return try database.writer.read { db in try Todo.fetchOne(db, key: id) }
    }

    // MARK: - The date a list implies

    func testADayListDatesWhatYouAddToIt() async {
        XCTAssertEqual(
            AppModel.defaultDate(for: .smart(.today), now: date(5, 14), calendar: calendar),
            date(5)
        )
        XCTAssertEqual(
            AppModel.defaultDate(for: .smart(.upcoming), now: date(5, 14), calendar: calendar),
            date(6)
        )
    }

    func testAProjectOrTagSaysNothingAboutWhen() async {
        for selection: SidebarSelection in [
            .project("p1"), .tag("t1"), .smart(.anytime), .smart(.stalled), .smart(.logbook)
        ] {
            XCTAssertNil(
                AppModel.defaultDate(for: selection, now: date(5, 14), calendar: calendar),
                "\(selection) should not date a task"
            )
        }
    }

    // MARK: - Which list wins

    func testAnExplicitContextBeatsTheWindowsList() async throws {
        let project = try await database.writer.write { db in
            try CatalogRepository.insert(db, Project(name: "Work"))
        }
        // The window is on Today, so without a context the task would be dated.
        model.query.selection = .smart(.today)

        let id = model.createTodo(
            title: "typed into the project list",
            context: CaptureContext(projectID: project.id)
        )

        let created = try XCTUnwrap(try todo(id))
        XCTAssertEqual(created.projectID, project.id)
        XCTAssertNil(created.dueAt, "a project list says nothing about when")
    }

    func testAContextWithoutAProjectDoesNotInheritTheWindows() async throws {
        let project = try await database.writer.write { db in
            try CatalogRepository.insert(db, Project(name: "Work"))
        }
        model.query.selection = .project(project.id)

        let id = model.createTodo(
            title: "typed into the agenda",
            context: CaptureContext(dueAt: date(5))
        )

        let created = try XCTUnwrap(try todo(id))
        XCTAssertNil(created.projectID, "the menu bar's agenda is not in a project")
        XCTAssertEqual(created.dueAt, date(5))
    }

    func testWithoutAContextTheWindowsListStillApplies() async throws {
        let project = try await database.writer.write { db in
            try CatalogRepository.insert(db, Project(name: "Work"))
        }
        model.query.selection = .project(project.id)

        let created = try XCTUnwrap(try todo(model.createTodo(title: "typed into the window")))
        XCTAssertEqual(created.projectID, project.id)
    }

    func testTypingADateBeatsBothOfThem() async throws {
        model.query.selection = .smart(.today)
        let id = model.createTodo(
            title: "explicitly tomorrow",
            dueAt: date(6),
            context: CaptureContext(dueAt: date(5))
        )
        XCTAssertEqual(try todo(id)?.dueAt, date(6))
    }

    // MARK: - The whole round trip

    func testATaskTypedIntoTheMenuBarLandsAtTheBottomOfToday() async throws {
        // The reported case: today already holds work whose titles sort before
        // anything you are about to type, and the window is on some other
        // list. Goes through the real repository, fetch and builder.
        let project = try await database.writer.write { db in
            try CatalogRepository.insert(db, Project(name: "Work"))
        }
        model.query.selection = .project(project.id)

        // `Calendar.current`, not the fixed UTC one this suite uses for its
        // own dates: the builder below is handed `.current`, and mixing the
        // two put the task on the wrong side of midnight — which the suite
        // caught for real, hours after the test was written.
        let today = Calendar.current.startOfDay(for: Date())
        // Inserted against the alphabet, so the two orderings cannot agree.
        for title in ["zebra", "carrots", "aardvark"] {
            _ = model.createTodo(title: title, context: CaptureContext(dueAt: today))
        }

        let added = try XCTUnwrap(
            model.createTodo(title: "beans", context: CaptureContext(dueAt: today))
        )

        let details = try await database.writer.read { db in
            try TodoRepository.fetchDetails(db, query: TodoQuery(selection: .smart(.today)))
        }
        let sections = AgendaBuilder.sections(
            blocks: [],
            allDay: details,
            now: Date(),
            calendar: .current
        )
        let todaySection = try XCTUnwrap(sections.first(where: { $0.kind == .today }))

        XCTAssertEqual(todaySection.items.last?.todo.id, added, "the newest task belongs last")
        XCTAssertEqual(
            todaySection.items.map(\.todo.title),
            ["zebra", "carrots", "aardvark", "beans"],
            "insertion order, not the alphabet"
        )
        XCTAssertNil(try todo(added)?.projectID, "it was not typed into the window's project")
    }

    // MARK: - Newest last

    func testEachNewTaskSortsAfterTheOneBeforeIt() async throws {
        let ids = ["first", "second", "third"].compactMap {
            model.createTodo(title: $0, context: CaptureContext(dueAt: date(5)))
        }
        let orders = try ids.compactMap { try todo($0)?.sortOrder }
        XCTAssertEqual(orders.count, 3)
        XCTAssertEqual(orders, orders.sorted(), "insertion order must be ascending sortOrder")
    }
}
