import Foundation

/// The whole command surface, in one place.
///
/// `cadence schema` publishes exactly this. That is the point of building it as
/// data: an agent can learn every command, argument and accepted value in one
/// call, rather than being handed a prompt somebody wrote by hand and has to
/// remember to update.
enum CommandTree {

    static var root: CommandSpec {
        CommandSpec(
            path: [],
            summary: "cadence — drive Cadence from a shell, or from your own agent.",
            discussion: """
                Commands are <noun> <verb>: `cadence task add`, `cadence timer \
                stop`. Every one takes --json, and the JSON is the contract — \
                the plain text is for reading and may change.

                Ids print as the first \(Resolve.shortIDLength) characters and \
                any unambiguous prefix is accepted back, the way git takes a \
                short SHA.

                Writes from here land in the database directly. They are not \
                staged for review, and the app's undo stack does not see them, \
                so `task rm` is the one thing that cannot be taken back — it \
                asks for --force when there is anything to lose.
                """,
            children: serving + [
                TaskCommands.spec,
                BlockCommands.spec,
                TimerCommands.spec,
                LogCommands.spec,
                CatalogCommands.projectSpec,
                CatalogCommands.tagSpec,
                ViewCommands.agenda,
                ViewCommands.free,
                ViewCommands.report,
                SyncCommand.spec,
                ConfigCommands.spec,
                MCP.spec,
                schema
            ]
        )
    }

    /// Only where there is no app to do it.
    private static var serving: [CommandSpec] {
        #if canImport(AppKit)
        []
        #else
        [ServeCommand.spec, DeviceCommands.spec]
        #endif
    }

    static var schema: CommandSpec {
        CommandSpec(
            path: ["schema"],
            summary: "Print every command, argument and accepted value as JSON.",
            discussion: """
                For a model rather than a person: one call and it knows the \
                tool. Generated from the same declarations that produce --help, \
                so the two cannot disagree.

                Touches nothing — no database, no settings — so it is safe to \
                run before anything has been set up.
                """,
            arguments: [.option("command", "path", "Only this command, e.g. \"task add\".")],
            examples: ["cadence schema", "cadence schema --command 'task add'"],
            run: { arguments, _ in
                var commands = root.runnable
                if let wanted = arguments.string("command") {
                    let needle = wanted.split(separator: " ").map(String.init)
                    commands = commands.filter { $0.path.starts(with: needle) }
                    guard !commands.isEmpty else {
                        throw CLIError.usage(
                            "No command matches '\(wanted)'.",
                            hint: "Run `cadence schema` for all of them."
                        )
                    }
                }

                let json: JSONValue = .object([
                    ("tool", .string("cadence")),
                    ("version", .string(Version.current)),
                    ("description", .string(root.summary)),
                    ("notes", .string(root.discussion ?? "")),
                    ("globalOptions", .array(GlobalOptions.specs.map(\.json))),
                    ("exitCodes", .object([
                        ("0", .string("done")),
                        ("1", .string("understood, could not be carried out")),
                        ("2", .string("the command line was wrong"))
                    ])),
                    ("commands", .array(commands.map(\.schemaJSON)))
                ])
                return CLIResult(
                    json: json,
                    // There is no second rendering: the schema *is* JSON. A
                    // prose version would be `--help`, which already exists.
                    text: json.encoded()
                )
            }
        )
    }

    /// Walks the tree, returning the command and the arguments left for it.
    static func resolve(_ words: [String]) throws -> (CommandSpec, [String]) {
        var command = root
        var index = 0

        while index < words.count {
            guard let next = command.child(words[index]) else { break }
            command = next
            index += 1
        }

        let rest = Array(words[index...])

        if command.run == nil {
            // A group was named but no verb, or a verb that does not exist.
            if let unknown = rest.first, !unknown.hasPrefix("-") {
                let names = command.children.compactMap(\.path.last)
                let nearest = names
                    .map { ($0, Invocation.distance(unknown, $0)) }
                    .filter { $0.1 <= 2 }
                    .min { $0.1 < $1.1 }?.0
                let attempted = ([command.displayPath] + [unknown])
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                throw CLIError.usage(
                    "Unknown command `\(attempted)`.",
                    hint: nearest.map { "Did you mean `\(command.displayPath) \($0)`?" }
                        ?? "Try: " + names.joined(separator: ", ")
                )
            }
        }

        return (command, rest)
    }
}

enum Version {
    /// Read from the binary's embedded Info.plist, which the build fills in
    /// from `MARKETING_VERSION` — the same value `scripts/release.sh` bumps.
    /// A literal here would be a second copy of the version, and the copy
    /// nobody edits is the one that lies.
    static let current: String = {
        if let bundled = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String { return bundled }
        // Linux has no Info.plist to embed. The image puts the same number in
        // a file beside the binary.
        let beside = Bundle.main.bundleURL.appendingPathComponent("VERSION")
        let written = try? String(contentsOf: beside, encoding: .utf8)
        return written?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    }()
}
