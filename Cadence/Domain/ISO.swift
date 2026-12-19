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

    static func string(_ date: Date) -> String { formatter.string(from: date) }

    /// Accepts full ISO-8601, fractional seconds, or a bare `yyyy-MM-dd`.
    static func date(_ text: String) -> Date? {
        formatter.date(from: text)
            ?? withFractional.date(from: text)
            ?? dateOnly.date(from: text)
    }
}
