import XCTest
@testable import Cadence

/// Pointing the menu bar at something other than today.
///
/// All of this is deliberately pure. The scope itself lives on
/// `Preferences.shared`, which is backed by the real `UserDefaults`, so a test
/// that set it through `AppModel` would be writing into whatever the person
/// running the tests has their own menu bar pointed at.
final class MenuBarScopeTests: XCTestCase {

    // MARK: - Surviving a relaunch

    func testEverySelectionSurvivesBeingWrittenAndReadBack() {
        let selections: [SidebarSelection] = [
            .smart(.today), .smart(.upcoming), .smart(.anytime),
            .smart(.stalled), .smart(.logbook),
            .project("1B9F0A3E-0000-4000-8000-000000000001"),
            .tag("deep-work"),
        ]
        for selection in selections {
            XCTAssertEqual(
                SidebarSelection(storageKey: selection.storageKey),
                selection,
                selection.storageKey
            )
        }
    }

    func testTheScopeItselfRoundTrips() {
        for scope: MenuBarScope in [
            .agenda,
            .list(.smart(.anytime)),
            .list(.project("proj-1")),
            .list(.tag("tag-1")),
        ] {
            XCTAssertEqual(MenuBarScope(storageKey: scope.storageKey), scope)
        }
    }

    /// An id with a dot in it must not be cut in half by the parser.
    func testAnIdentifierContainingASeparatorIsNotTruncated() {
        let selection = SidebarSelection.project("a.b.c")
        XCTAssertEqual(SidebarSelection(storageKey: selection.storageKey), selection)
    }

    /// Falling back rather than failing: an unreadable key should leave the
    /// menu bar showing the agenda, not showing nothing.
    func testRubbishReadsBackAsTheAgenda() {
        for key in ["", "agenda", "smart", "smart.", "nonsense", "smart.nosuchlist", ".x"] {
            XCTAssertEqual(MenuBarScope(storageKey: key), .agenda, key)
        }
    }

    // MARK: - When the thing it points at is deleted

    func testASmartListAndTheAgendaAreAlwaysAlive() {
        for scope: MenuBarScope in [.agenda, .list(.smart(.stalled))] {
            XCTAssertTrue(scope.stillExists(projectIDs: [], tagIDs: []))
        }
    }

    func testADeletedProjectOrTagNoLongerExists() {
        let project = MenuBarScope.list(.project("gone"))
        let tag = MenuBarScope.list(.tag("gone"))

        XCTAssertTrue(project.stillExists(projectIDs: ["gone"], tagIDs: []))
        XCTAssertFalse(project.stillExists(projectIDs: ["other"], tagIDs: ["gone"]))

        XCTAssertTrue(tag.stillExists(projectIDs: [], tagIDs: ["gone"]))
        XCTAssertFalse(tag.stillExists(projectIDs: ["gone"], tagIDs: ["other"]))
    }

    // MARK: - The order they come out in

    private func detail(_ title: String, due: Date? = nil, block: Date? = nil, order: Double = 0)
        -> TodoDetail
    {
        var todo = Todo(title: title, dueAt: due)
        todo.sortOrder = order
        return TodoDetail(
            todo: todo,
            blocks: block.map {
                [TimeBlock(taskID: todo.id, startAt: $0, endAt: $0.addingTimeInterval(1800))]
            } ?? []
        )
    }

    private func day(_ d: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 9))!
    }

    func testDatedWorkComesFirstAndInDateOrder() {
        let rows = [
            detail("No date at all"),
            detail("Due Friday", due: day(18)),
            detail("Blocked Tuesday", block: day(15)),
        ].sortedForMenuBar()

        XCTAssertEqual(
            rows.map(\.todo.title),
            ["Blocked Tuesday", "Due Friday", "No date at all"]
        )
    }

    /// The reason the sort is in Swift rather than SQL: a block and a due date
    /// are two columns to the database and one ordering to the eye.
    func testABlockAndADueDateAreOrderedAgainstEachOther() {
        let rows = [
            detail("Due Wednesday", due: day(16)),
            detail("Blocked Monday", block: day(14)),
        ].sortedForMenuBar()

        XCTAssertEqual(rows.map(\.todo.title), ["Blocked Monday", "Due Wednesday"])
    }

    /// A task that is both blocked and due goes by the block: that is when it
    /// is actually going to be worked on.
    func testTheBlockWinsOverTheDueDate() {
        let both = detail("Both", due: day(20), block: day(14))
        XCTAssertEqual(both.menuBarSortDate, day(14))
    }

    func testUndatedWorkKeepsItsManualOrderRatherThanShuffling() {
        let rows = [
            detail("Third", order: 3),
            detail("First", order: 1),
            detail("Second", order: 2),
        ].sortedForMenuBar()

        XCTAssertEqual(rows.map(\.todo.title), ["First", "Second", "Third"])
    }

    // MARK: - What the header says about the list below it

    private func summary(_ rows: [TodoDetail]) -> AppModel.ScopeSummary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return AppModel.ScopeSummary(rows: rows, now: day(15), calendar: calendar)
    }

    func testTheHeaderCountsTheListItIsPointedAt() {
        let result = summary([detail("one"), detail("two"), detail("three")])
        XCTAssertEqual(result.total, 3)
        XCTAssertEqual(result.text, "3 open")
    }

    func testOneTaskIsNotSaidInThePlural() {
        XCTAssertEqual(summary([detail("alone")]).text, "1 open")
    }

    func testAnEmptyListSaysSoRatherThanZero() {
        let result = summary([])
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.text, "Nothing here")
    }

    func testLateWorkIsCalledOutWithoutHidingTheTotal() {
        // A project's late work is still its work, so it stays in the count
        // and is named beside it rather than instead of it.
        let result = summary([
            detail("overdue", due: day(10)),
            detail("also overdue", block: day(11)),
            detail("due later", due: day(20)),
            detail("no date at all")
        ])
        XCTAssertEqual(result.total, 4)
        XCTAssertEqual(result.late, 2)
        XCTAssertEqual(result.text, "4 open · 2 late")
    }

    func testTodaysWorkIsNotLateYet() {
        let result = summary([detail("due today", due: day(15))])
        XCTAssertEqual(result.late, 0)
        XCTAssertEqual(result.text, "1 open")
    }

    func testABlockCountsAsTheDateWhenThereIsNoDueDate() {
        XCTAssertEqual(summary([detail("blocked last week", block: day(8))]).late, 1)
    }

    // MARK: - The number in the menu bar itself

    private func badge(_ scope: MenuBarScope, rows: Int, today: Int) -> String {
        AppModel.statusItemCount(scope: scope, scopedRows: rows, todayRemaining: today)
    }

    func testTheBadgeCountsTheListThePopoverIsPointedAt() {
        // The reported case: a tag holding three tasks under a badge saying 7.
        XCTAssertEqual(badge(.list(.tag("hobby")), rows: 3, today: 7), "3")
        XCTAssertEqual(badge(.list(.project("p1")), rows: 12, today: 7), "12")
    }

    func testTheBadgeStillCountsTodayWhenThatIsWhatIsShown() {
        XCTAssertEqual(badge(.agenda, rows: 3, today: 7), "7")
    }

    func testTheBadgeAndTheHeaderCannotDisagree() {
        // Both read the same rows, so there is no arrangement where the menu
        // bar says one number and the line above the list says another.
        let rows = [detail("one"), detail("two"), detail("three")]
        let header = summary(rows)
        XCTAssertEqual(
            badge(.list(.tag("hobby")), rows: rows.count, today: 99),
            "\(header.total)"
        )
    }

    func testNothingToShowShowsNothingRatherThanAZero() {
        XCTAssertEqual(badge(.list(.project("empty")), rows: 0, today: 7), "")
        XCTAssertEqual(badge(.agenda, rows: 5, today: 0), "")
    }
}
