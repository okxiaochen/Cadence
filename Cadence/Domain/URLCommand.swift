import Foundation

/// `cadence://` — what gets the *app* to do something.
///
/// For humans and their launchers: a Raycast script, a shell alias, a git hook.
/// Anything that wants an answer back should use the `cadence` command instead,
/// which reads the database directly and returns JSON; a URL can only fire and
/// forget.
///
/// Everything here goes through the same `CaptureParser` and `AppModel` as
/// typing into the composer, so a task filed from a script is indistinguishable
/// from one filed by hand — including undo.
enum URLCommand {
    case add(String)
    case start(taskID: String?)
    case stop
    case show(taskID: String)
    case report
    case settings
    /// `cadence sync` — reconciling the Reminders mirror needs EventKit, which
    /// is granted to an application and not to a command, so the command hands
    /// the job here.
    case sync

    /// `cadence://add?text=Fix%20the%20thing%20%23bug%20~1h%20tomorrow`
    ///
    /// The whole capture grammar works, since the text is handed to the same
    /// parser the composer uses.
    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "cadence" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Both `cadence://add?…` and `cadence:///add?…` reach here; the host is
        // empty in the second form, which is what a shell tends to produce.
        let action = (url.host?.isEmpty == false ? url.host : url.path.replacingOccurrences(of: "/", with: ""))?
            .lowercased()

        switch action {
        case "add":
            guard let text = value("text") ?? value("title"), !text.isEmpty else { return nil }
            self = .add(text)
        case "start":
            self = .start(taskID: value("id"))
        case "stop":
            self = .stop
        case "show":
            guard let id = value("id") else { return nil }
            self = .show(taskID: id)
        case "report":
            self = .report
        case "sync":
            self = .sync
        case "settings", "preferences":
            self = .settings
        default:
            return nil
        }
    }
}
