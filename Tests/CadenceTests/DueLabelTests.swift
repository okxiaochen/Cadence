import XCTest
@testable import Cadence

/// Seven rows each carrying a red "118d overdue" is a column of arithmetic,
/// and red on every row makes red mean nothing. These cover the rule that
/// replaced it.
final class DueLabelTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private let now = DateComponents(
        calendar: Calendar(identifier: .gregorian),
        timeZone: TimeZone(identifier: "UTC"),
        year: 2026, month: 8, day: 5, hour: 12
    ).date!

    private func due(_ dayOffset: Int) -> Format.DueLabel {
        let date = calendar.date(byAdding: .day, value: dayOffset, to: now)!
        return Format.due(date, now: now, calendar: calendar)
    }

    func testWorkYouCouldStillRescueTodayIsSaidLoudly() {
        XCTAssertEqual(due(-1).text, "Yesterday")
        XCTAssertEqual(due(-1).tone, .late)
        XCTAssertEqual(due(-3).text, "3d overdue")
        XCTAssertEqual(due(-3).tone, .late)
        XCTAssertEqual(due(-6).tone, .late)
    }

    func testPastAWeekItIsAFactRatherThanAnAlarm() {
        XCTAssertEqual(due(-7).tone, .stale)
        XCTAssertEqual(due(-118).tone, .stale)
    }

    /// The count coarsens, because 118 implies a precision nobody acts on.
    func testTheCountCoarsensWithDistance() {
        XCTAssertEqual(due(-7).text, "1w overdue")
        XCTAssertEqual(due(-20).text, "2w overdue")
        XCTAssertEqual(due(-118).text, "3mo overdue")
    }

    func testNothingThatIsNotLateIsEverMarkedLate() {
        for offset in [0, 1, 2, 6, 7, 40] {
            XCTAssertEqual(due(offset).tone, .neutral, "day \(offset)")
        }
    }

    func testTodayAndTomorrowStillSaySo() {
        XCTAssertEqual(due(0).text, "Today")
        XCTAssertEqual(due(1).text, "Tomorrow")
    }

    /// The text alone has to carry it where there is no colour.
    func testTheWordsAloneSayWhetherItIsLate() {
        XCTAssertTrue(Format.relativeDue(
            calendar.date(byAdding: .day, value: -118, to: now)!,
            now: now, calendar: calendar
        ).contains("overdue"))
    }
}
