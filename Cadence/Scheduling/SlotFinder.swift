import Foundation

/// A concrete slot, scored, ready to be chosen between. Never a range for
/// somebody else to do maths on: whoever picks — a person, a command, once a
/// model — picks from candidates rather than working out when you are free.
struct SlotCandidate: Equatable, Codable {
    var start: Date
    var end: Date
    /// Lower is better. Composed of the reasons below.
    var score: Double
    var reasons: [String]

    var interval: DateInterval { DateInterval(start: start, end: end) }
}

struct SlotConstraints {
    var durationMinutes: Int
    var range: DateInterval
    /// Minutes of breathing room to leave around existing commitments.
    var bufferMinutes: Int = 0
    /// Times of day, not moments: "never before 9am" has to mean that on every
    /// day searched, not only the first one.
    ///
    /// They were `Date?` while working hours existed, and the bug was hidden —
    /// an absolute `notBefore` clipped day one and silently did nothing to day
    /// two, which nobody noticed because working hours were doing the real
    /// bounding. With the hours gone these *are* the bounding, so they have to
    /// be right.
    var notBefore: TimeOfDay?
    var notAfter: TimeOfDay?
    var granularityMinutes: Int = 15
    var limit: Int = 8
}

enum SlotFinder {

    /// Ranked slots that fit `constraints`, given what is already busy. Pure
    /// and deterministic: same inputs, same output.
    static func find(
        constraints: SlotConstraints,
        busy: [DateInterval],
        calendar: Calendar = .current
    ) -> [SlotCandidate] {
        let duration = TimeInterval(max(5, constraints.durationMinutes) * 60)
        let buffer = TimeInterval(max(0, constraints.bufferMinutes) * 60)

        let padded = FreeBusy.merge(busy.map {
            DateInterval(
                start: $0.start.addingTimeInterval(-buffer),
                end: $0.end.addingTimeInterval(buffer)
            )
        })

        var candidates: [SlotCandidate] = []

        for day in days(in: constraints.range, calendar: calendar) {
            let windows = dayWindows(day: day, constraints: constraints, calendar: calendar)

            for window in windows {
                for free in FreeBusy.gaps(in: window, busy: padded)
                where free.duration >= duration {
                    candidates.append(contentsOf: slots(
                        in: free,
                        duration: duration,
                        constraints: constraints,
                        calendar: calendar
                    ))
                }
            }
        }

        return Array(
            candidates
                .sorted { lhs, rhs in
                    lhs.score != rhs.score ? lhs.score < rhs.score : lhs.start < rhs.start
                }
                .prefix(max(1, constraints.limit))
        )
    }

    // MARK: - Pieces

    private static func days(in range: DateInterval, calendar: Calendar) -> [Date] {
        var result: [Date] = []
        var cursor = calendar.startOfDay(for: range.start)
        while cursor < range.end {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    /// The searchable part of one day: the whole of it, clipped to the
    /// request's range and to the not-before/not-after times of day.
    private static func dayWindows(
        day: Date,
        constraints: SlotConstraints,
        calendar: Calendar
    ) -> [DateInterval] {
        let midnight = calendar.startOfDay(for: day)
        let whole = DateInterval(start: midnight, duration: 86_400)
        guard var window = whole.intersection(with: constraints.range) else { return [] }

        if let notBefore = constraints.notBefore,
           let floor = time(notBefore, on: midnight, calendar: calendar),
           floor > window.start {
            guard floor < window.end else { return [] }
            window = DateInterval(start: floor, end: window.end)
        }
        if let notAfter = constraints.notAfter,
           let ceiling = time(notAfter, on: midnight, calendar: calendar),
           ceiling < window.end {
            guard ceiling > window.start else { return [] }
            window = DateInterval(start: window.start, end: ceiling)
        }
        return window.duration > 0 ? [window] : []
    }

    /// A time of day placed on a particular day. `24:00` means the end of it,
    /// which `date(bySettingHour:)` cannot express.
    private static func time(
        _ time: TimeOfDay,
        on midnight: Date,
        calendar: Calendar
    ) -> Date? {
        calendar.date(
            byAdding: .minute,
            value: time.hour * 60 + time.minute,
            to: midnight
        )
    }

    /// Candidate starts inside one free window, on the snap grid.
    private static func slots(
        in free: DateInterval,
        duration: TimeInterval,
        constraints: SlotConstraints,
        calendar: Calendar
    ) -> [SlotCandidate] {
        let step = TimeInterval(max(5, constraints.granularityMinutes) * 60)
        var result: [SlotCandidate] = []
        var start = CalendarLayout.snap(free.start, to: constraints.granularityMinutes, calendar: calendar)
        if start < free.start { start = start.addingTimeInterval(step) }

        // At most a handful per window; the model does not need every offset.
        while start.addingTimeInterval(duration) <= free.end && result.count < 3 {
            var reasons: [String] = []
            // Hours from the start of the whole search, so candidates order
            // earliest-first *across* days, not within each day separately.
            var score = start.timeIntervalSince(constraints.range.start) / 3600

            if abs(free.duration - duration) < 60 {
                score -= 0.5
                reasons.append("fills the gap exactly")
            }
            if start == free.start {
                reasons.append("starts as soon as you are free")
            }

            result.append(SlotCandidate(
                start: start,
                end: start.addingTimeInterval(duration),
                score: score,
                reasons: reasons
            ))
            start = start.addingTimeInterval(max(step, duration / 2))
        }
        return result
    }
}
