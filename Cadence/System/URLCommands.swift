import AppKit
import Foundation

/// What the app does with a `cadence://` link once it has been read.
@MainActor
enum URLCommandHandler {

    /// Runs a command and says whether the main window should come forward.
    /// Filing a task from a script should not steal focus; asking to see
    /// something obviously should.
    @discardableResult
    static func handle(_ url: URL, model: AppModel, openWindow: (String) -> Void) -> Bool {
        guard let command = URLCommand(url) else { return false }

        switch command {
        case .add(let text):
            let parsed = CaptureParser.parse(text)
            guard !parsed.isEmpty else { return false }
            model.createTodo(
                title: parsed.title,
                tagNames: parsed.tagNames,
                priority: parsed.priority,
                estimateMinutes: parsed.estimateMinutes,
                dueAt: parsed.dueAt,
                scheduledAt: parsed.scheduledAt,
                repeats: parsed.repeats
            )
            return false

        case .start(let taskID):
            if let taskID {
                model.startTimer(for: taskID)
            } else {
                // No id: the same guess ⌥⇧Space makes.
                model.toggleTimerForFocusedTask()
            }
            return false

        case .stop:
            model.stopAllTimers()
            return false

        case .show(let taskID):
            model.inspect(taskID)
            NSApp.activate(ignoringOtherApps: true)
            openWindow("main")
            return true

        case .report:
            NSApp.activate(ignoringOtherApps: true)
            openWindow("report")
            return true

        case .sync:
            // Deliberately does not activate: `cadence sync` is something a
            // script runs, and a terminal losing focus to a window nobody asked
            // for is the behaviour that makes people stop running the script.
            Task { await model.syncReminders() }
            return false

        case .settings:
            // So "where do I set that?" can be answered with something to
            // click rather than a path through three levels of tab.
            NSApp.activate(ignoringOtherApps: true)
            // Two names for one action: SwiftUI renamed it with the Settings
            // scene in macOS 14 and older responders still answer to the old
            // one. Sending only the new name did nothing at all here, which is
            // the failure worth guarding — a menu action that silently does
            // not fire looks exactly like a broken link.
            for name in ["showSettingsWindow:", "showPreferencesWindow:"] {
                if NSApp.sendAction(Selector((name)), to: nil, from: nil) { break }
            }
            return false
        }
    }
}
