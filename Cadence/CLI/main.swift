import Foundation

/// `cadence` — the command line Cadence is driven by.
///
/// There is no AI in the app and no server in this binary. An agent gets at
/// your tasks by running a command, which is a thing every agent already knows
/// how to do: no port to open, no token to mint, no client to pair. The app
/// does not even have to be running.

// MARK: - Argument intake

#if !canImport(AppKit)
// Tasks are nobody else's to read, and a Linux box has other people on it.
umask(0o077)
ServerPerson.adopt()
#endif

var words = Array(CommandLine.arguments.dropFirst())
var globals = GlobalOptions()

// Global options are pulled out wherever they appear, so `cadence --json task
// list` and `cadence task list --json` are the same command. An agent that has
// learned one habit should not have to learn the other.
var remaining: [String] = []
var index = 0
while index < words.count {
    let word = words[index]
    index += 1
    switch word {
    case "--json":
        globals.json = true
    case "--help", "-h":
        globals.wantsHelp = true
    case "--version", "-v":
        globals.wantsVersion = true
    case "--db", "--now":
        guard index < words.count else {
            Terminal.fail(.usage("\(word) needs a value.", hint: nil), json: globals.json)
        }
        let value = words[index]
        index += 1
        if word == "--db" { globals.databasePath = value } else { globals.now = parse(now: value) }
    default:
        if word.hasPrefix("--db=") {
            globals.databasePath = String(word.dropFirst(5))
        } else if word.hasPrefix("--now=") {
            globals.now = parse(now: String(word.dropFirst(6)))
        } else {
            remaining.append(word)
        }
    }
}

func parse(now value: String) -> Date {
    guard let parsed = ISO.date(value) else {
        Terminal.fail(
            .usage(
                "--now wants an ISO 8601 moment, got '\(value)'.",
                hint: "For example 2026-12-19T09:00:00Z."
            ),
            json: globals.json
        )
    }
    return parsed
}

// MARK: - Dispatch

if globals.wantsVersion {
    Terminal.succeed(
        CLIResult(
            json: .object([("tool", .string("cadence")), ("version", .string(Version.current))]),
            text: "cadence \(Version.current)"
        ),
        json: globals.json
    )
}

do {
    let (command, arguments) = try CommandTree.resolve(remaining)

    // A group with no verb prints its own help rather than erroring: `cadence
    // task` is somebody finding their way, not somebody making a mistake.
    if globals.wantsHelp || command.run == nil {
        Terminal.help(command, json: globals.json)
    }

    let invocation = try Invocation(arguments, spec: command, globals: globals)
    let context = CLIContext(now: globals.now, databasePath: globals.databasePath)
    #if !canImport(AppKit)
    MainActor.assumeIsolated {
        SharedCalendar.shared.open(besideDatabaseAt: context.resolvedDatabaseURL)
        context.meetings = SharedCalendar.shared.asMeetings
    }
    #endif
    let result = try command.run!(invocation, context)
    Terminal.succeed(result, json: globals.json)
} catch let error as CLIError {
    Terminal.fail(error, json: globals.json)
} catch {
    Terminal.fail(.failure(error.localizedDescription, hint: nil), json: globals.json)
}
