import Foundation

/// The periods worth looking back over. Deliberately short: a report you have
/// to configure is one nobody opens.
enum ReportRange: String, CaseIterable, Identifiable, Hashable {
    case thisWeek, lastWeek, thisMonth, last30

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisWeek: "This week"
        case .lastWeek: "Last week"
        case .thisMonth: "This month"
        case .last30: "30 days"
        }
    }

    func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2   // Monday, as the calendar grid uses.
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = startOfToday.addingTimeInterval(86_400)

        switch self {
        case .thisWeek:
            let start = weekCalendar.dateInterval(of: .weekOfYear, for: now)?.start ?? startOfToday
            return DateInterval(start: start, end: endOfToday)
        case .lastWeek:
            let thisWeek = weekCalendar.dateInterval(of: .weekOfYear, for: now)?.start ?? startOfToday
            let start = calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek
            return DateInterval(start: start, end: thisWeek)
        case .thisMonth:
            let start = calendar.dateInterval(of: .month, for: now)?.start ?? startOfToday
            return DateInterval(start: start, end: endOfToday)
        case .last30:
            let start = calendar.date(byAdding: .day, value: -30, to: startOfToday) ?? startOfToday
            return DateInterval(start: start, end: endOfToday)
        }
    }

    func subtitle(now: Date, calendar: Calendar = .current) -> String {
        let interval = self.interval(now: now, calendar: calendar)
        let last = interval.end.addingTimeInterval(-1)
        return "\(Format.date(interval.start)) – \(Format.date(last))"
    }
}
