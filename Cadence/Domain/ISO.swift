import Foundation

/// ISO-8601 dates, for the places a date has to survive being written down:
/// a group's stable id, a `cadence://` link, anything a tool reads back.
///
/// Lived in the AI tool catalogue until the catalogue went, which is the wrong
/// place for it — `TodoGrouper` was already using it to key a day, and that has
/// nothing to do with a model. Pure, so it belongs here.
enum ISO {
    static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let withFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let dateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter
    }()

    /// A moment with no zone on it, which is this Mac's own time: what a person
    /// writes, and what `cadence --help` says it takes. Parsed strictly and
    /// without the user's locale, whose calendar may not be this one.
    private static let local: [DateFormatter] = [
        "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }

    static func string(_ date: Date) -> String { formatter.string(from: date) }

    /// Accepts full ISO-8601, fractional seconds, a date and time with no zone
    /// (this Mac's), or a bare `yyyy-MM-dd`.
    static func date(_ text: String) -> Date? {
        formatter.date(from: text)
            ?? withFractional.date(from: text)
            ?? local.lazy.compactMap { $0.date(from: text) }.first
            ?? dateOnly.date(from: text)
    }
}
