import Foundation

/// How the person reads a date: the order of day and month, and whether a
/// clock has twelve hours or twenty-four.
///
/// On a Mac that is the system's to say. A Linux server has no such setting —
/// Foundation there answers `en_001` whatever the environment says — so it is
/// told, by the Mac that syncs with it, and until then writes dates the way
/// the interface's own language does.
enum Region {
    #if os(macOS)
    static var locale: Locale { .autoupdatingCurrent }
    static var firstWeekday: Int { Calendar.current.firstWeekday }
    #else
    nonisolated(unsafe) static var locale = Locale(identifier: "en_US")
    static var firstWeekday: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.firstWeekday
    }
    #endif
}
