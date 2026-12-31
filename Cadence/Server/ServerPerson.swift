#if !canImport(AppKit)
import Foundation

/// Whose tasks these are, as far as it changes what a time means.
///
/// "Tomorrow" is a question about where somebody is, and a server is usually
/// somewhere else — or nowhere, in UTC. The Mac that syncs with it says, and
/// says again when it lands in another country. Kept in the settings, so that
/// `cadence task add … tomorrow 2pm` typed into a shell on the server means
/// two o'clock for its owner too.
enum ServerPerson {
    private static let key = "syncPerson"

    private static var known: SyncExchange.Person? {
        UserDefaults.forCadence.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(SyncExchange.Person.self, from: $0) }
    }

    static var accent: String? { known?.accent }

    /// Before anything has asked what time it is.
    static func adopt() {
        guard let person = known else { return }
        if TimeZone(identifier: person.timeZone) != nil {
            setenv("TZ", person.timeZone, 1)
            tzset()
            NSTimeZone.resetSystemTimeZone()
            NSTimeZone.default = NSTimeZone.system
        }
        Region.locale = Locale(identifier: person.locale)
    }

    @MainActor
    static func learn(_ person: SyncExchange.Person) {
        guard person != known, let data = try? JSONEncoder().encode(person) else { return }
        UserDefaults.forCadence.set(data, forKey: key)
        _ = UserDefaults.forCadence.synchronize()
        // Formatters and calendars all over the program were made in the old
        // time zone. Starting again is a second, happens when somebody flies
        // somewhere, and leaves none of them behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { restart() }
    }

    private static func restart() {
        var arguments = CommandLine.arguments.map { strdup($0) }
        arguments.append(nil)
        execv("/proc/self/exe", arguments)
        // Only reached if it could not. The next start picks it up.
    }
}
#endif
