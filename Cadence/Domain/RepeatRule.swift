import Foundation

/// How often a task comes round again.
///
/// Days, weeks on given weekdays, a day of the month, a day of the year, and
/// every so many of any of them. Kept as the iCalendar text for the same thing
/// (`FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH`), which is a format that will still
/// mean this in ten years, and said in the words that are also how one is
/// typed: `phrase` and `RepeatRule(phrase:)` are each other's opposite.
struct RepeatRule: Hashable {
    enum Unit: String, CaseIterable { case day, week, month, year }

    var unit: Unit
    /// Every so many of them.
    var every = 1
    /// For weeks: 1 is Sunday, as `Calendar` has it.
    var weekdays: Set<Int> = []
    /// For months and years. The 31st of a shorter month is its last day.
    var day: Int?
    /// For years.
    var month: Int?
    /// The last day it may fall on, as `stamp`. Nothing is for ever.
    var until: String?

    // MARK: - Kept

    private static let codes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
    private static let frequencies: [Unit: String] = [.day: "DAILY", .week: "WEEKLY", .month: "MONTHLY", .year: "YEARLY"]

    var storage: String {
        var parts = ["FREQ=" + Self.frequencies[unit]!]
        if every > 1 { parts.append("INTERVAL=\(every)") }
        if let month { parts.append("BYMONTH=\(month)") }
        if let day { parts.append("BYMONTHDAY=\(day)") }
        if !weekdays.isEmpty { parts.append("BYDAY=" + inOrder.map { Self.codes[$0 - 1] }.joined(separator: ",")) }
        if let until { parts.append("UNTIL=" + until.replacingOccurrences(of: "-", with: "")) }
        return parts.joined(separator: ";")
    }

    /// Nothing for a rule this version does not know how to follow.
    init?(storage: String) {
        var fields: [String: String] = [:]
        for part in storage.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { return nil }
            fields[pair[0]] = pair[1]
        }
        guard let frequency = fields.removeValue(forKey: "FREQ"),
              let unit = Self.frequencies.first(where: { $0.value == frequency })?.key else { return nil }
        self.init(unit: unit)
        if let text = fields.removeValue(forKey: "INTERVAL") {
            guard let count = Int(text), count > 0 else { return nil }
            every = count
        }
        if let text = fields.removeValue(forKey: "BYMONTH") {
            guard let value = Int(text), (1...12).contains(value) else { return nil }
            month = value
        }
        if let text = fields.removeValue(forKey: "BYMONTHDAY") {
            guard let value = Int(text), (1...31).contains(value) else { return nil }
            day = value
        }
        if let text = fields.removeValue(forKey: "BYDAY") {
            for code in text.split(separator: ",") {
                guard let index = Self.codes.firstIndex(of: String(code)) else { return nil }
                weekdays.insert(index + 1)
            }
        }
        if let text = fields.removeValue(forKey: "UNTIL") {
            guard text.count == 8, text.allSatisfy(\.isNumber) else { return nil }
            until = "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))"
        }
        guard fields.isEmpty else { return nil }
    }

    init(unit: Unit, every: Int = 1, weekdays: Set<Int> = [], day: Int? = nil, month: Int? = nil) {
        self.unit = unit
        self.every = every
        self.weekdays = weekdays
        self.day = day
        self.month = month
    }

    /// A week begins on Monday here whatever it does on screen: two copies
    /// counting every other week have to count the same weeks.
    private var inOrder: [Int] { weekdays.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 } }

    // MARK: - Said

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// "every month on the 1st". Not in the reader's language, like the rest of
    /// what can be typed.
    var phrase: String {
        guard let until else { return often }
        let parts = until.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return often }
        return "\(often) until \(Self.months[parts[1] - 1]) \(parts[2]), \(parts[0])"
    }

    /// Without when it stops.
    var often: String {
        let unitName = every == 1 ? "every \(unit.rawValue)" : "every \(every) \(unit.rawValue)s"
        switch unit {
        case .day:
            return unitName
        case .week:
            guard !weekdays.isEmpty else { return unitName }
            if every == 1, weekdays.count == 7 { return "every day" }
            let days = inOrder
            let name: String
            if days == [2, 3, 4, 5, 6] {
                if every == 1 { return "every weekday" }
                name = "weekdays"
            } else if days == [7, 1] {
                if every == 1 { return "every weekend" }
                name = "Sat and Sun"
            } else if days.count == 1 {
                name = Self.dayNames[days[0] - 1]
            } else {
                let short = days.map { String(Self.dayNames[$0 - 1].prefix(3)) }
                name = short.dropLast().joined(separator: ", ") + " and " + short.last!
            }
            return every == 1 ? "every \(name)" : "\(unitName) on \(name)"
        case .month:
            guard let day else { return unitName }
            return day == 31 ? "\(unitName) on the last day" : "\(unitName) on the \(Self.ordinal(day))"
        case .year:
            guard let day, let month else { return unitName }
            return "\(unitName) on \(Self.months[month - 1]) \(day)"
        }
    }

    var title: String { phrase.prefix(1).uppercased() + phrase.dropFirst() }

    private static func ordinal(_ day: Int) -> String {
        switch day {
        case 11, 12, 13: "\(day)th"
        case _ where day % 10 == 1: "\(day)st"
        case _ where day % 10 == 2: "\(day)nd"
        case _ where day % 10 == 3: "\(day)rd"
        default: "\(day)th"
        }
    }

    // MARK: - Worked out

    /// With whatever was left unsaid taken from the day it starts on: "every
    /// month" on a task for the 5th is the 5th of every month.
    func resolved(for date: Date, calendar: Calendar) -> RepeatRule {
        var rule = self
        switch unit {
        case .day: break
        case .week:
            if weekdays.isEmpty { rule.weekdays = [calendar.component(.weekday, from: date)] }
        case .month:
            if day == nil { rule.day = calendar.component(.day, from: date) }
        case .year:
            if day == nil || month == nil {
                rule.day = calendar.component(.day, from: date)
                rule.month = calendar.component(.month, from: date)
            }
        }
        return rule
    }

    /// The first day it could fall on, counting `day` itself.
    func first(onOrAfter day: Date, calendar: Calendar) -> Date {
        var rule = resolved(for: day, calendar: calendar)
        rule.every = 1
        return rule.next(from: day, notBefore: day, calendar: calendar)
    }

    /// The first day at or after `earliest` that the rule falls on, counting
    /// from the occurrence on `start`. What was missed in between is passed over.
    func next(from start: Date, notBefore earliest: Date, calendar: Calendar) -> Date {
        let rule = resolved(for: start, calendar: calendar)
        let start = calendar.startOfDay(for: start)
        let earliest = max(calendar.startOfDay(for: earliest), start)
        func days(_ from: Date, _ to: Date) -> Int { calendar.dateComponents([.day], from: from, to: to).day ?? 0 }
        func plus(_ count: Int, _ from: Date) -> Date { calendar.date(byAdding: .day, value: count, to: from) ?? from }
        func clamped(_ monthStart: Date) -> Date {
            let length = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 28
            return plus(min(rule.day ?? 1, length) - 1, monthStart)
        }
        func monthStart(_ date: Date) -> Date {
            calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        }

        switch unit {
        case .day:
            let gap = days(start, earliest)
            return plus((gap + every - 1) / every * every, start)
        case .week:
            let monday = plus(-((calendar.component(.weekday, from: start) + 5) % 7), start)
            var week = days(monday, earliest) / 7 / every * every
            while true {
                for weekday in rule.inOrder {
                    let day = plus(week * 7 + (weekday + 5) % 7, monday)
                    if day >= earliest { return day }
                }
                week += every
            }
        case .month, .year:
            var base = monthStart(start)
            var step = every
            if unit == .year {
                let year = calendar.component(.year, from: start)
                base = calendar.date(from: DateComponents(year: year, month: rule.month, day: 1)) ?? base
                step = every * 12
            }
            let gap = calendar.dateComponents([.month], from: base, to: monthStart(earliest)).month ?? 0
            var months = max(0, gap) / step * step
            while true {
                let day = clamped(calendar.date(byAdding: .month, value: months, to: base) ?? base)
                if day >= earliest { return day }
                months += step
            }
        }
    }

    /// Whether it is over by `day`.
    func hasEnded(by day: Date, calendar: Calendar) -> Bool {
        until.map { Self.stamp(day, calendar: calendar) > $0 } ?? false
    }

    // MARK: - A day, as it is kept

    /// "2027-02-01": a day and not a moment, so that it is the same day to a
    /// server in another time zone.
    static func stamp(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func day(_ stamp: String, calendar: Calendar) -> Date? {
        let parts = stamp.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

// MARK: - Typed

extension RepeatRule {
    /// The whole of `text` as a rule: "every 2 weeks on mon and thu", or the
    /// same without the "every", or "weekly".
    init?(phrase text: String, now: Date = Date(), calendar: Calendar = .current) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for (word, meaning) in [
            ("daily", "every day"), ("weekly", "every week"), ("fortnightly", "every 2 weeks"), ("monthly", "every month"),
            ("yearly", "every year"), ("annually", "every year"), ("weekdays", "every weekday"), ("weekends", "every weekend")
        ] where text == word || text.hasPrefix(word + " ") {
            text = meaning + text.dropFirst(word.count)
        }
        if !text.hasPrefix("every ") { text = "every " + text }
        guard let (rule, rest) = Self.find(in: text, now: now, calendar: calendar),
              rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self = rule
    }

    /// The first rule in a line being typed, and the line without it. Only
    /// "every …" counts: "Write the daily report" is a title.
    static func find(in text: String, now: Date, calendar: Calendar) -> (rule: RepeatRule, rest: String)? {
        let names = DatePhraseParser.weekdays.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        let days = #"((?:\#(names))s?\b(?:(?:\s*,\s*(?:and\s+)?|\s+and\s+|\s*&\s*)(?:\#(names))s?\b)*)"#
        let months = monthNames
        let number = #"(3[01]|[12]\d|0?[1-9])"#
        let count = #"(?:(other|[1-9]\d{0,2})(?:st|nd|rd|th)?\s+)?"#
        // A bare number after "on" is a day, unless it is the start of a time.
        let notTime = #"(?!\s*(?:am|pm)\b|[:/\d])"#

        func counted(_ text: String) -> Int { text.lowercased() == "other" ? 2 : Int(text) ?? 1 }
        func weekdays(_ text: String) -> Set<Int> {
            Set(text.lowercased().components(separatedBy: CharacterSet.letters.inverted).compactMap {
                DatePhraseParser.weekdays[$0] ?? DatePhraseParser.weekdays[String($0.dropLast())]
            })
        }

        let forms: [(String, ([String]) -> RepeatRule?)] = [
            (#"weekdays?\b"#, { _ in RepeatRule(unit: .week, weekdays: [2, 3, 4, 5, 6]) }),
            (#"weekends?\b"#, { _ in RepeatRule(unit: .week, weekdays: [1, 7]) }),
            (#"(other\s+)?\#(days)"#, { RepeatRule(unit: .week, every: $0[0].isEmpty ? 1 : 2, weekdays: weekdays($0[1])) }),
            (#"\#(count)weeks?\s+on\s+(?:\#(days)|(weekdays)\b)"#, {
                RepeatRule(unit: .week, every: counted($0[0]), weekdays: $0[2].isEmpty ? weekdays($0[1]) : [2, 3, 4, 5, 6])
            }),
            (#"\#(count)months?\s+(?:on\s+)?(?:the\s+)?last\s+day\b"#, { RepeatRule(unit: .month, every: counted($0[0]), day: 31) }),
            (#"\#(count)months?\s+(?:on\s+)?(?:the\s+)?\#(number)(?:st|nd|rd|th)\b"#, {
                RepeatRule(unit: .month, every: counted($0[0]), day: Int($0[1]))
            }),
            (#"\#(count)months?\s+on\s+(?:the\s+)?\#(number)\b\#(notTime)"#, {
                RepeatRule(unit: .month, every: counted($0[0]), day: Int($0[1]))
            }),
            (#"\#(count)years?\s+on\s+(\#(months))\s+\#(number)(?:st|nd|rd|th)?\b\#(notTime)"#, {
                yearly(counted($0[0]), month: $0[1], day: $0[2])
            }),
            (#"\#(count)years?\s+on\s+(?:the\s+)?\#(number)(?:st|nd|rd|th)?\s+(?:of\s+)?(\#(months))\b"#, {
                yearly(counted($0[0]), month: $0[2], day: $0[1])
            }),
            (#"\#(count)years?\s+on\s+(1[0-2]|0?[1-9])/\#(number)\b"#, {
                yearly(counted($0[0]), month: $0[1], day: $0[2])
            }),
            (#"\#(count)(day|week|month|year)s?\b"#, {
                let count = counted($0[0])
                return Unit(rawValue: $0[1].lowercased()).map { RepeatRule(unit: $0, every: count) }
            }),
            (#"\#(number)(?:st|nd|rd|th)(?:\s+of\s+(?:the|each|every)\s+month)?\b(?!\s+(?:\#(names))\b)"#, {
                RepeatRule(unit: .month, day: Int($0[0]))
            })
        ]
        for (pattern, make) in forms {
            guard let (groups, range) = text.groups(#"(?:^|(?<=\s))every\s+"# + pattern), var rule = make(groups) else { continue }
            var rest = text.replacingCharacters(in: range, with: " ")
            if let (last, range) = end(in: rest, now: now, calendar: calendar) {
                rule.until = stamp(last, calendar: calendar)
                rest.replaceSubrange(range, with: " ")
            }
            return (rule, rest)
        }
        return nil
    }

    private static let monthNames = [
        "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
        "sept", "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"
    ].joined(separator: "|")

    private static func monthNumber(_ name: String) -> Int? {
        months.firstIndex { name.lowercased().hasPrefix($0.lowercased()) }.map { $0 + 1 }
    }

    /// "until Dec 31", and the other ways of giving a day. One with no year is
    /// the next there is; a month by itself is the whole of it.
    private static func end(in text: String, now: Date, calendar: Calendar) -> (Date, Range<String.Index>)? {
        let today = calendar.startOfDay(for: now)
        func date(_ year: String, _ month: Int?, _ day: Int?) -> Date? {
            guard let month, (1...12).contains(month) else { return nil }
            func inYear(_ year: Int) -> Date? {
                guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                      let length = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
                let day = day ?? length
                guard (1...length).contains(day) else { return nil }
                return calendar.date(byAdding: .day, value: day - 1, to: first)
            }
            if let year = Int(year) { return inYear(year < 100 ? 2000 + year : year) }
            let this = calendar.component(.year, from: today)
            return inYear(this).flatMap { $0 >= today ? $0 : nil } ?? inYear(this + 1)
        }
        let names = DatePhraseParser.weekdays.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        let day = #"(\d{1,2})(?:st|nd|rd|th)?"#
        let forms: [(String, ([String]) -> Date?)] = [
            (#"(\d{4})-(\d{1,2})-(\d{1,2})\b"#, { date($0[0], Int($0[1]), Int($0[2])) }),
            (#"(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?\b"#, { date($0[2], Int($0[0]), Int($0[1])) }),
            (#"(\#(monthNames))\s+\#(day)\b(?:,?\s*(\d{4})\b)?"#, { date($0[2], monthNumber($0[0]), Int($0[1])) }),
            (#"\#(day)\s+(?:of\s+)?(\#(monthNames))\b(?:,?\s*(\d{4})\b)?"#, { date($0[2], monthNumber($0[1]), Int($0[0])) }),
            (#"(\#(monthNames))\b(?:\s+(\d{4})\b)?"#, { date($0[1], monthNumber($0[0]), nil) }),
            (#"(\#(names))\b"#, { DatePhraseParser.parse($0[0], now: now, calendar: calendar).date })
        ]
        for (pattern, make) in forms {
            if let (groups, range) = text.groups(#"(?:^|(?<=\s)),?\s*until\s+(?:the\s+)?"# + pattern), let last = make(groups) {
                return (last, range)
            }
        }
        return nil
    }

    private static func yearly(_ every: Int, month: String, day: String) -> RepeatRule? {
        guard let month = monthNumber(month) ?? Int(month), let day = Int(day),
              day <= [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] else { return nil }
        return RepeatRule(unit: .year, every: every, day: day, month: month)
    }
}

private extension String {
    /// Every group of the first match, the ones that took no part as "".
    func groups(_ pattern: String) -> ([String], Range<String.Index>)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              let whole = Range(match.range, in: self) else { return nil }
        return ((1..<match.numberOfRanges).map { Range(match.range(at: $0), in: self).map { String(self[$0]) } ?? "" }, whole)
    }
}
