import Foundation

/// `cadence sync` — the one command that cannot be carried out here.
///
/// Mirroring tasks to Apple Reminders goes through EventKit, and EventKit
/// access is granted to an *application*, by its signed identity, after the
/// system has asked the user about it. A command line tool asking would either
/// be refused silently or ask again on every invocation, so this hands the job
/// to the app instead and says that is what it did.
enum SyncCommand {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["sync"],
            summary: "Ask the app to reconcile the Apple Reminders mirror.",
            discussion: """
                This needs Cadence itself, and will launch it if it is not \
                running. Nothing happens unless the mirror is switched on in \
                Settings › Calendar; it is off by default.

                Everything else in this tool works with the app closed. This \
                does not, and a command that quietly did nothing would be worse \
                than one that says so.
                """,
            arguments: [.flag("wait", "Give the app a moment and report that it was asked.")],
            examples: ["cadence sync"],
            run: { arguments, _ in
                #if !canImport(AppKit)
                throw CLIError.failure(
                    "Apple Reminders can only be reached from a Mac.",
                    hint: "Run this on a Mac that syncs with this server."
                )
                #else
                try open("cadence://sync")
                if arguments.flag("wait") { Thread.sleep(forTimeInterval: 1.5) }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("delegatedTo", .string("Cadence.app")),
                        ("message", .string("Asked the app to sync. Check Settings › Calendar for the result."))
                    ]),
                    text: "Asked Cadence to sync. The result shows in Settings › Calendar."
                )
                #endif
            }
        )
    }

    /// Hands a `cadence://` URL to the app.
    ///
    /// Shells out to `open` rather than using `NSWorkspace` so this target
    /// stays free of AppKit — a tool an agent runs in a loop should not be
    /// starting a window server connection to file a task.
    static func open(_ url: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", url]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw CLIError.failure(
                "Could not reach the app: \(error.localizedDescription)",
                hint: nil
            )
        }
        guard process.terminationStatus == 0 else {
            throw CLIError.failure(
                "The system could not open \(url).",
                hint: "Cadence has to have been launched at least once for cadence:// to be registered."
            )
        }
    }
}
