import Foundation

/// A moment somebody typed, and whether they said a time of day.
///
/// The distinction carries real weight here: `--due tomorrow` is a day, and a
/// day in this app means a due date; `--at "tomorrow 3pm"` is a moment, and a
/// moment means a time block. One parser answering both questions is what keeps
/// `cadence task add "pay rent tomorrow"` and `--due tomorrow` from landing in
/// different places.
struct Moment: Equatable {
    var date: Date
    var hasTimeOfDay: Bool

    /// Midnight on the day this falls in.
    func startOfDay(_ calendar: Calendar) -> Date { calendar.startOfDay(for: date) }
}

enum When {

    /// Accepts, in order: `now`; ISO 8601 and `yyyy-MM-dd`; a signed offset
    /// like `+3d` or `-90m`; and the same phrases quick capture understands —
    /// `today`, `tomorrow`, `friday`, `next monday`, `in 2 weeks`, `3pm`,
    /// `15:30`, `8/12`, and combinations such as `tomorrow 14:00`.
    static func parse(
        _ text: String,
        now: Date,
        calendar: Calendar,
        argument: String
    ) throws -> Moment {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIError.usage("\(argument) is empty.", hint: grammar)
        }

        if trimmed.lowercased() == "now" { return Moment(date: now, hasTimeOfDay: true) }

        if let parsed = ISO.date(trimmed) {
            // `2026-12-19` is a day; `2026-12-19T14:00` is a moment.
            let saysTime = trimmed.contains("T") || trimmed.contains(":")
            return Moment(date: parsed, hasTimeOfDay: saysTime)
        }

        if let offset = relative(trimmed, now: now, calendar: calendar) { return offset }

        let result = DatePhraseParser.parse(trimmed, now: now, calendar: calendar)
        let leftover = result.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.date != nil || result.timeOfDay != nil, leftover.isEmpty else {
            throw CLIError.usage(
                "Could not read \(argument) from '\(text)'.",
                hint: grammar
            )
        }

        if let time = result.timeOfDay {
            let day = result.date ?? calendar.startOfDay(for: now)
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = time.hour
            components.minute = time.minute
            guard var moment = calendar.date(from: components) else {
                throw CLIError.usage("Could not read \(argument) from '\(text)'.", hint: grammar)
            }
            // A bare time that has already gone means tomorrow — the same
            // reading the capture field gives it, so "15:00" never files
            // something into this morning.
            if result.date == nil, moment < now,
               let bumped = calendar.date(byAdding: .day, value: 1, to: moment) {
                moment = bumped
            }
            return Moment(date: moment, hasTimeOfDay: true)
        }

        return Moment(date: calendar.startOfDay(for: result.date!), hasTimeOfDay: false)
    }

    /// `+3d`, `-1w`, `+2h`, `+90m`.
    private static func relative(_ text: String, now: Date, calendar: Calendar) -> Moment? {
        let pattern = #"^([+-])(\d+)\s*(m|min|mins|h|hr|hrs|d|day|days|w|week|weeks)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let signRange = Range(match.range(at: 1), in: text),
              let amountRange = Range(match.range(at: 2), in: text),
              let unitRange = Range(match.range(at: 3), in: text),
              let amount = Int(text[amountRange])
        else { return nil }

        let sign = text[signRange] == "-" ? -1 : 1
        let unit = text[unitRange].lowercased()
        let value = sign * amount

        switch unit.first {
        case "m":
            return calendar.date(byAdding: .minute, value: value, to: now)
                .map { Moment(date: $0, hasTimeOfDay: true) }
        case "h":
            return calendar.date(byAdding: .hour, value: value, to: now)
                .map { Moment(date: $0, hasTimeOfDay: true) }
        case "d":
            return calendar.date(byAdding: .day, value: value, to: calendar.startOfDay(for: now))
                .map { Moment(date: $0, hasTimeOfDay: false) }
        case "w":
            return calendar.date(byAdding: .day, value: value * 7, to: calendar.startOfDay(for: now))
                .map { Moment(date: $0, hasTimeOfDay: false) }
        default:
            return nil
        }
    }

    /// A bare time of day — `9am`, `09:00`, `6pm`, `18:30`, `24:00`.
    ///
    /// Reuses the capture grammar's own reader so one time is written one way
    /// everywhere, then insists nothing else was in the string: `--not-before
    /// tuesday` is a mistake worth reporting rather than quietly ignoring.
    static func timeOfDay(_ text: String) -> TimeOfDay? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "24:00" || trimmed.lowercased() == "midnight" {
            return TimeOfDay(hour: 24, minute: 0)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let result = DatePhraseParser.parse(trimmed, now: Date(), calendar: calendar)
        guard let time = result.timeOfDay, result.date == nil,
              result.remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return time
    }

    static let grammar = """
        Accepted: now | 2026-12-19 | 2026-12-19T14:30 | +3d | -1w | today | tomorrow \
        | friday | next monday | in 2 weeks | 3pm | 15:30 | "tomorrow 14:00"
        """
}

extension Invocation {
    /// Reads a `<when>` option.
    func moment(_ name: String, _ context: CLIContext) throws -> Moment? {
        guard let raw = string(name) else { return nil }
        return try When.parse(raw, now: context.now, calendar: context.calendar, argument: "--\(name)")
    }

    func repeatRule(_ name: String, _ context: CLIContext) throws -> RepeatRule? {
        guard let raw = string(name) else { return nil }
        guard let rule = RepeatRule(phrase: raw, now: context.now, calendar: context.calendar) else {
            throw CLIError.usage(
                "--\(name) cannot read '\(raw)'.",
                hint: "For example \"every day\", \"every weekday\", \"every mon and thu\", \"every 2 weeks on monday\", "
                    + "\"every month on the 1st\", \"every month on the last day\", \"every year on Feb 1\", \"every day until Dec 31\"."
            )
        }
        return rule
    }

    func day(_ name: String, _ context: CLIContext) throws -> Date? {
        try moment(name, context)?.startOfDay(context.calendar)
    }

    /// Reads a `<time>` option: a time of day with no date attached, because
    /// "never before 9am" has to mean that on every day searched.
    func timeOfDay(_ name: String) throws -> TimeOfDay? {
        guard let raw = string(name) else { return nil }
        guard let parsed = When.timeOfDay(raw) else {
            throw CLIError.usage(
                "--\(name) wants a time of day, got '\(raw)'.",
                hint: "For example 9am, 09:00, 6pm, 18:30."
            )
        }
        return parsed
    }
}
