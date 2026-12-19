import XCTest
@testable import Cadence

/// `cadence free` is built on this, and the point of it is that availability is
/// worked out here — deterministically — rather than guessed at by whoever is
/// asking. So it gets tested hard.
final class SlotFinderTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-08-05 is a Wednesday; the 8th and 9th are the weekend.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour, minute: minute))!
    }

    private func interval(_ day: Int, _ from: Int, _ to: Int) -> DateInterval {
        DateInterval(start: date(day, from), end: date(day, to))
    }

    private func find(
        minutes: Int,
        from: Date,
        to: Date,
        busy: [DateInterval] = [],
        buffer: Int = 0,
        notBefore: TimeOfDay? = nil,
        notAfter: TimeOfDay? = nil,
        limit: Int = 8
    ) -> [SlotCandidate] {
        SlotFinder.find(
            constraints: SlotConstraints(
                durationMinutes: minutes,
                range: DateInterval(start: from, end: to),
                bufferMinutes: buffer,
                notBefore: notBefore,
                notAfter: notAfter,
                limit: limit
            ),
            busy: busy,
            calendar: calendar
        )
    }

    // MARK: - Basics

    func testEveryProposedSlotHasTheRequestedDuration() {
        let slots = find(minutes: 45, from: date(5, 0), to: date(6, 0))
        XCTAssertFalse(slots.isEmpty)
        for slot in slots {
            XCTAssertEqual(slot.interval.duration, 45 * 60)
        }
    }

    func testSlotsNeverOverlapBusyTime() {
        let busy = [interval(5, 10, 12), interval(5, 14, 15)]
        let slots = find(minutes: 60, from: date(5, 0), to: date(6, 0), busy: busy)

        XCTAssertFalse(slots.isEmpty)
        for slot in slots {
            for taken in busy {
                XCTAssertFalse(
                    slot.interval.overlaps(taken),
                    "\(slot.start) collides with \(taken)"
                )
            }
        }
    }

    func testNoSlotsWhenTheDayIsFull() {
        let slots = find(minutes: 60, from: date(5, 0), to: date(6, 0), busy: [interval(5, 0, 24)])
        XCTAssertTrue(slots.isEmpty)
    }

    func testNoSlotsWhenNothingIsLongEnough() {
        // One hour left at the end of the day, and a two-hour task.
        let busy = [interval(5, 0, 12), interval(5, 12, 23)]
        let slots = find(minutes: 120, from: date(5, 0), to: date(6, 0), busy: busy)
        XCTAssertTrue(slots.isEmpty)
    }

    // MARK: - The whole day is searched

    func testTheWholeDayIsOfferedWhenNothingSaysOtherwise() {
        // Working hours used to bound this to 9–18. They are gone, so an empty
        // day is open from midnight — an early morning is a real answer to
        // "when am I free", and the caller says so with --not-before if not.
        let slots = find(minutes: 60, from: date(5, 0), to: date(6, 0))
        XCTAssertEqual(slots.first?.start, date(5, 0))
    }

    func testTheWeekendIsSearchedLikeAnyOtherDay() {
        // Saturday the 8th. It used to come back empty.
        XCTAssertFalse(find(minutes: 60, from: date(8, 0), to: date(9, 0)).isEmpty)
    }

    // MARK: - Ranking

    func testEarlierSlotsRankFirst() {
        let slots = find(minutes: 30, from: date(5, 0), to: date(8, 0))
        XCTAssertFalse(slots.isEmpty)

        let starts = slots.map(\.start)
        XCTAssertEqual(starts, starts.sorted(), "candidates should be offered earliest-first")
    }

    func testAnExactFitIsOfferedAndLabelled() {
        // Wednesday has a wide-open afternoon; Thursday has a precise 60-minute
        // hole. Ordering stays earliest-first, but the exact fit is surfaced
        // among the candidates and says why it is a good choice.
        let busy = [
            interval(5, 0, 14), interval(5, 18, 24),
            interval(6, 0, 13), interval(6, 14, 24)   // exactly 13:00–14:00 free
        ]
        let slots = find(minutes: 60, from: date(5, 0), to: date(7, 0), busy: busy, limit: 50)
        let exact = slots.first { $0.start == date(6, 13) }
        XCTAssertNotNil(exact)
        XCTAssertTrue(exact?.reasons.contains("fills the gap exactly") ?? false)
    }

    func testLimitIsRespected() {
        XCTAssertLessThanOrEqual(find(minutes: 30, from: date(5, 0), to: date(8, 0), limit: 3).count, 3)
    }

    // MARK: - Constraints

    func testBufferKeepsSlotsAwayFromExistingCommitments() {
        let busy = [interval(5, 10, 11)]
        let slots = find(minutes: 30, from: date(5, 0), to: date(6, 0), busy: busy, buffer: 15)

        for slot in slots {
            XCTAssertFalse(slot.interval.overlaps(
                DateInterval(start: date(5, 9, 45), end: date(5, 11, 15))
            ))
        }
    }

    func testNotBeforeTrimsTheStartOfTheWindow() {
        let slots = find(
            minutes: 60, from: date(5, 0), to: date(6, 0),
            notBefore: TimeOfDay(hour: 14, minute: 0)
        )
        XCTAssertFalse(slots.isEmpty)
        for slot in slots {
            XCTAssertGreaterThanOrEqual(slot.start, date(5, 14))
        }
    }

    func testNotAfterTrimsTheEndOfTheWindow() {
        let slots = find(
            minutes: 60, from: date(5, 0), to: date(6, 0),
            notAfter: TimeOfDay(hour: 12, minute: 0)
        )
        XCTAssertFalse(slots.isEmpty)
        for slot in slots {
            XCTAssertLessThanOrEqual(slot.end, date(5, 12))
        }
    }

    /// The one that matters. `notBefore` used to be an absolute `Date`, which
    /// clipped the first day of a search and silently did nothing to the rest —
    /// invisible while working hours were doing the real bounding.
    func testTimeOfDayBoundsApplyToEveryDayNotJustTheFirst() {
        let slots = find(
            minutes: 60, from: date(5, 0), to: date(8, 0),
            notBefore: TimeOfDay(hour: 14, minute: 0),
            notAfter: TimeOfDay(hour: 16, minute: 0),
            limit: 50
        )
        XCTAssertFalse(slots.isEmpty)

        var daysSeen: Set<Int> = []
        for slot in slots {
            let day = calendar.component(.day, from: slot.start)
            daysSeen.insert(day)
            XCTAssertGreaterThanOrEqual(slot.start, date(day, 14))
            XCTAssertLessThanOrEqual(slot.end, date(day, 16))
        }
        XCTAssertEqual(daysSeen, [5, 6, 7], "every day in the range should be searched")
    }

    func testImpossibleConstraintsYieldNothingRatherThanSomethingWrong() {
        let slots = find(
            minutes: 120,
            from: date(5, 0),
            to: date(6, 0),
            notBefore: TimeOfDay(hour: 16, minute: 0),
            notAfter: TimeOfDay(hour: 17, minute: 0)
        )
        XCTAssertTrue(slots.isEmpty)
    }

    func testStartsLandOnTheSnapGrid() {
        let busy = [interval(5, 9, 10)]   // free from 10:00
        let slots = find(minutes: 30, from: date(5, 0), to: date(6, 0), busy: busy)
        for slot in slots {
            let minute = calendar.component(.minute, from: slot.start)
            XCTAssertEqual(minute % 15, 0, "start \(slot.start) is off the 15-minute grid")
        }
    }

    func testSearchIsBoundedByTheRequestedRange() {
        let slots = find(minutes: 30, from: date(5, 11), to: date(5, 13))
        XCTAssertFalse(slots.isEmpty)
        for slot in slots {
            XCTAssertGreaterThanOrEqual(slot.start, date(5, 11))
            XCTAssertLessThanOrEqual(slot.end, date(5, 13))
        }
    }
}
