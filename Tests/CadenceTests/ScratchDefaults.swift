import Foundation

/// A throwaway `UserDefaults` domain that really goes away.
///
/// `removePersistentDomain(forName:)` empties the domain in memory but leaves
/// the plist on disk, because `cfprefsd` writes its cache back out afterwards.
/// Several hundred `CadenceTests-<uuid>.plist` files had accumulated in
/// `~/Library/Preferences` before anybody looked, from tests that each made a
/// fresh suite and cleaned none of them up.
enum ScratchDefaults {

    static func make(_ prefix: String) -> (name: String, defaults: UserDefaults) {
        let name = "\(prefix).\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            fatalError("could not open a scratch defaults domain")
        }
        return (name, defaults)
    }

    static func remove(_ name: String) {
        let defaults = UserDefaults(suiteName: name)
        defaults?.removePersistentDomain(forName: name)
        defaults?.synchronize()
        // And the file, which the call above does not take with it.
        let plist = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/\(name).plist")
        try? FileManager.default.removeItem(at: plist)
    }
}
