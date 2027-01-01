import Foundation

/// What to call the stretch of days the calendar is showing.
///
/// Its own type because two places name it — the calendar's header bar when
/// there is a list beside it, and the window title when the calendar is the
/// whole of the detail — and one of them being a near-miss of the other is
/// exactly the kind of thing nobody notices for a year.
enum CalendarRange {

    /// A month is more than its own days, so it is named and not measured.
    static func title(forMonthOf anchor: Date) -> String {
        anchor.formatted(.dateTime.locale(Region.locale).month(.wide).year())
    }

    static func title(for days: [Date], calendar: Calendar = .current) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        if days.count == 1 {
            return first.formatted(.dateTime.locale(Region.locale).weekday(.wide).month(.wide).day())
        }
        if calendar.isDate(first, equalTo: last, toGranularity: .month) {
            return "\(first.formatted(.dateTime.locale(Region.locale).month(.wide).day()))–"
                + "\(last.formatted(.dateTime.locale(Region.locale).day())), \(first.formatted(.dateTime.locale(Region.locale).year()))"
        }
        return "\(first.formatted(.dateTime.locale(Region.locale).month(.abbreviated).day())) – "
            + "\(last.formatted(.dateTime.locale(Region.locale).month(.abbreviated).day()))"
    }
}
