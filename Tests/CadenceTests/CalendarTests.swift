import XCTest
@testable import Cadence

final class CalendarTests: XCTestCase {

    /// A throwaway `UserDefaults` domain, removed in teardown.
    ///
    /// Each of these writes a plist under `~/Library/Preferences`, and a fresh
    /// UUID per test with nothing cleaning up left several hundred of them
    /// behind before anybody looked.
    private var defaultsSuite: String!

    private func scratchPreferences() -> UserDefaults {
        if let defaultsSuite { return UserDefaults(suiteName: defaultsSuite)! }
        let scratch = ScratchDefaults.make("CadenceTests")
        defaultsSuite = scratch.name
        return scratch.defaults
    }

    override func tearDown() {
        if let defaultsSuite {
            ScratchDefaults.remove(defaultsSuite)
            self.defaultsSuite = nil
        }
        super.tearDown()
    }

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-08-05 is a Wednesday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour, minute: minute))!
    }

    private func interval(_ day: Int, _ from: Int, _ to: Int) -> DateInterval {
        DateInterval(start: date(day, from), end: date(day, to))
    }

    // MARK: - FreeBusy

    func testMergeCollapsesOverlappingAndTouchingIntervals() {
        let merged = FreeBusy.merge([
            interval(5, 9, 11),
            interval(5, 10, 12),   // overlaps
            interval(5, 12, 13),   // touches
            interval(5, 15, 16)    // separate
        ])
        XCTAssertEqual(merged, [interval(5, 9, 13), interval(5, 15, 16)])
    }

    func testMergeDropsZeroLengthIntervals() {
        XCTAssertTrue(FreeBusy.merge([DateInterval(start: date(5, 9), end: date(5, 9))]).isEmpty)
    }

    func testGapsAroundBusyTime() {
        let free = FreeBusy.gaps(
            in: interval(5, 9, 18),
            busy: [interval(5, 10, 11), interval(5, 14, 15)]
        )
        XCTAssertEqual(free, [interval(5, 9, 10), interval(5, 11, 14), interval(5, 15, 18)])
    }

    func testGapsWhenBusyCoversTheWholeWindow() {
        XCTAssertTrue(FreeBusy.gaps(in: interval(5, 9, 18), busy: [interval(5, 8, 20)]).isEmpty)
    }

    func testGapsIgnoreBusyTimeOutsideTheWindow() {
        let free = FreeBusy.gaps(in: interval(5, 9, 12), busy: [interval(5, 6, 8), interval(5, 13, 14)])
        XCTAssertEqual(free, [interval(5, 9, 12)])
    }

    func testOpeningsRespectMinimumDuration() {
        let openings = FreeBusy.openings(
            in: [interval(5, 9, 18)],
            busy: [interval(5, 10, 11), interval(5, 11, 14)],
            minimumMinutes: 90
        )
        // 9–10 is only 60 minutes, so just 14–18 survives.
        XCTAssertEqual(openings, [interval(5, 14, 18)])
    }

    func testTouchingIntervalsDoNotCountAsOverlapping() {
        XCTAssertFalse(interval(5, 9, 10).overlaps(interval(5, 10, 11)))
        XCTAssertTrue(interval(5, 9, 11).overlaps(interval(5, 10, 12)))
    }

    // MARK: - Snapping

    func testSnapRoundsToNearestBoundary() {
        XCTAssertEqual(
            CalendarLayout.snap(date(5, 9, 7), to: 15, calendar: calendar),
            date(5, 9, 0)
        )
        XCTAssertEqual(
            CalendarLayout.snap(date(5, 9, 8), to: 15, calendar: calendar),
            date(5, 9, 15)
        )
        XCTAssertEqual(
            CalendarLayout.snap(date(5, 9, 38), to: 30, calendar: calendar),
            date(5, 9, 30)
        )
    }

    // MARK: - Scales

    func testWeekScaleStartsOnMonday() {
        // Anchored on Wednesday the 5th, the week runs Mon 3rd – Sun 9th.
        let days = CalendarScale.week.days(anchoredAt: date(5, 12), calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(calendar.component(.day, from: days[0]), 3)
        XCTAssertEqual(calendar.component(.day, from: days[6]), 9)
    }

    func testThreeDayScaleStartsAtTheAnchor() {
        let days = CalendarScale.threeDay.days(anchoredAt: date(5, 12), calendar: calendar)
        XCTAssertEqual(days.map { calendar.component(.day, from: $0) }, [5, 6, 7])
    }

    // MARK: - Overlap packing

    private func scheduled(_ title: String, _ day: Int, _ from: Int, _ to: Int) -> ScheduledBlock {
        let todo = Todo(title: title)
        return ScheduledBlock(
            block: TimeBlock(taskID: todo.id, startAt: date(day, from), endAt: date(day, to)),
            todo: todo,
            project: nil
        )
    }

    func testNonOverlappingBlocksEachTakeTheFullWidth() {
        let positioned = CalendarLayout.position(
            [scheduled("A", 5, 9, 10), scheduled("B", 5, 11, 12)],
            days: [date(5, 0)],
            calendar: calendar
        )
        XCTAssertEqual(positioned.count, 2)
        XCTAssertTrue(positioned.allSatisfy { $0.columnCount == 1 && $0.column == 0 })
    }

    func testOverlappingBlocksSplitIntoColumns() {
        let positioned = CalendarLayout.position(
            [scheduled("A", 5, 9, 11), scheduled("B", 5, 10, 12)],
            days: [date(5, 0)],
            calendar: calendar
        )
        XCTAssertEqual(Set(positioned.map(\.columnCount)), [2])
        XCTAssertEqual(Set(positioned.map(\.column)), [0, 1])
    }

    func testTransitiveOverlapFormsOneCluster() {
        // A overlaps B, B overlaps C, but A and C do not touch. All three still
        // share a cluster so their widths line up.
        let positioned = CalendarLayout.position(
            [scheduled("A", 5, 9, 11), scheduled("B", 5, 10, 13), scheduled("C", 5, 12, 14)],
            days: [date(5, 0)],
            calendar: calendar
        )
        XCTAssertEqual(Set(positioned.map(\.columnCount)), [2])
        // C can reuse A's column because A has finished by then.
        let byTitle = Dictionary(uniqueKeysWithValues: positioned.map { ($0.block.todo.title, $0.column) })
        XCTAssertEqual(byTitle["A"], 0)
        XCTAssertEqual(byTitle["B"], 1)
        XCTAssertEqual(byTitle["C"], 0)
    }

    func testBlocksAreAssignedToTheRightDayColumn() {
        let positioned = CalendarLayout.position(
            [scheduled("Wed", 5, 9, 10), scheduled("Fri", 7, 9, 10)],
            days: [date(5, 0), date(6, 0), date(7, 0)],
            calendar: calendar
        )
        let byTitle = Dictionary(uniqueKeysWithValues: positioned.map { ($0.block.todo.title, $0.dayIndex) })
        XCTAssertEqual(byTitle["Wed"], 0)
        XCTAssertEqual(byTitle["Fri"], 2)
    }

    func testBlocksOutsideTheVisibleDaysAreDropped() {
        let positioned = CalendarLayout.position(
            [scheduled("Elsewhere", 20, 9, 10)],
            days: [date(5, 0)],
            calendar: calendar
        )
        XCTAssertTrue(positioned.isEmpty)
    }

    // MARK: - Working hours

    /// Working hours are gone; the grid now opens an hour before the earliest
    /// thing actually on it, so the first thing you see is work rather than an
    /// empty 9am somebody's preferences once claimed.
    func testTheGridOpensAnHourBeforeTheEarliestBlock() {
        XCTAssertEqual(
            CalendarLayout.openingHour(startingAt: [date(5, 11), date(5, 14)], calendar: calendar),
            10
        )
    }

    func testTheGridFallsBackToTheAssumedHourWhenTheDayIsEmpty() {
        XCTAssertEqual(
            CalendarLayout.openingHour(startingAt: [], calendar: calendar),
            CalendarLayout.assumedStartHour
        )
    }

    func testTheGridDoesNotScrollAboveMidnight() {
        XCTAssertEqual(
            CalendarLayout.openingHour(startingAt: [date(5, 0, 30)], calendar: calendar),
            0
        )
    }

    @MainActor
    func testHourHeightIsClampedToUsableZoom() async {
        let preferences = Preferences(defaults: scratchPreferences())
        preferences.hourHeight = 5_000
        XCTAssertEqual(preferences.hourHeight, 200)
        preferences.hourHeight = 1
        XCTAssertEqual(preferences.hourHeight, 24)
    }

    // MARK: - Resizing

    // MARK: - Adjacent blocks must not collide

    func testBackToBackBlocksSitInTheSameColumn() {
        let positioned = CalendarLayout.position(
            [scheduled("A", 5, 9, 11), scheduled("B", 5, 11, 12)],
            days: [date(5, 0)],
            calendar: calendar
        )
        XCTAssertTrue(positioned.allSatisfy { $0.column == 0 && $0.columnCount == 1 })
    }

    // MARK: - Width expansion

    func testABlockWidensWhenNothingOverlapsItToTheRight() {
        // Three columns: A spans the morning, B and C sit beside it, then D
        // reuses B's column after B has finished. Nothing remains in column 2
        // during D's window, so D should widen into it rather than leave a gap.
        let positioned = CalendarLayout.position(
            [
                scheduled("A", 5, 9, 12),
                scheduled("B", 5, 9, 10),
                scheduled("C", 5, 9, 10),
                ScheduledBlock(
                    block: TimeBlock(taskID: "d", startAt: date(5, 10, 30), endAt: date(5, 11)),
                    todo: Todo(id: "d", title: "D"), project: nil
                )
            ],
            days: [date(5, 0)],
            calendar: calendar
        )
        let byTitle = Dictionary(uniqueKeysWithValues: positioned.map { ($0.block.todo.title, $0) })

        XCTAssertEqual(byTitle["A"]?.columnCount, 3)
        XCTAssertEqual(byTitle["A"]?.span, 1, "A overlaps both neighbours, so it stays narrow")
        XCTAssertEqual(byTitle["D"]?.span, 2, "nothing overlaps D to its right")
    }

    // MARK: - Which drag a press starts

}
