import Foundation

/// Cadence as an AI that has no shell sees it.
///
/// Claude on a phone cannot run `cadence`, but it can speak the Model Context
/// Protocol to an address. This is that, and it is deliberately not a second
/// description of the app: every tool is one of the commands in `CommandTree`,
/// its schema made from the same `ArgSpec`s that make `--help`, and calling it
/// runs the same function. What is written here is only which commands, and
/// how the answer is put for a reader that has nothing else to go on.
///
/// Two ways in, one implementation: `cadence serve` answers it at `/mcp`, for
/// an AI somebody has let in (`AgentAccess`), and `cadence mcp` over standard
/// input and output, for a program on the same machine.
enum MCP {

    // MARK: - Which commands

    struct Tool {
        var command: CommandSpec
        var title: String
        /// Only looks.
        var reads = false
        /// Writes over something that is not kept anywhere else.
        var overwrites = false

        var name: String { command.path.joined(separator: "_").replacingOccurrences(of: "-", with: "_") }
    }

    /// Nothing here deletes for good. An AI that has misunderstood can cancel
    /// a task, which keeps it; the commands that cannot be taken back stay
    /// with somebody who has a shell to type them in. Nor do the settings, the
    /// list of devices or anything about the server belong to it.
    static let tools: [Tool] = {
        let chosen: [(path: String, title: String, reads: Bool, overwrites: Bool)] = [
            ("agenda", "See what is scheduled", true, false),
            ("free", "Find free time", true, false),
            ("task list", "List tasks", true, false),
            ("task show", "Look at one task", true, false),
            ("task add", "Add a task", false, false),
            ("task edit", "Change a task", false, true),
            ("task done", "Mark tasks finished", false, false),
            ("task reopen", "Reopen tasks", false, false),
            ("task move", "Move a task", false, false),
            ("task tag", "Tag a task", false, false),
            ("task untag", "Take tags off a task", false, false),
            ("block add", "Schedule a task", false, false),
            ("block move", "Move a time block", false, false),
            ("block resize", "Change a time block's length", false, false),
            ("block rm", "Take a task off the calendar", false, true),
            ("project list", "List projects", true, false),
            ("project add", "Add a project", false, false),
            ("tag list", "List tags", true, false),
            ("log note", "Add a note to a task", false, false),
            ("log time", "Record time spent", false, false),
            ("report", "See where time went", true, false),
            ("timer status", "See what is being timed", true, false),
            ("timer start", "Start a timer", false, false),
            ("timer stop", "Stop a timer", false, false),
            ("timer stop-all", "Stop every timer", false, false),
        ]
        let commands = Dictionary(uniqueKeysWithValues: CommandTree.root.runnable.map { ($0.displayPath, $0) })
        return chosen.compactMap { entry in
            commands[entry.path].map {
                Tool(command: $0, title: entry.title, reads: entry.reads, overwrites: entry.overwrites)
            }
        }
    }()

    /// Where a command's own discussion is about being typed at a Mac, or
    /// sends the reader to a command that is not offered here.
    private static let instead = [
        "free": """
            Works around time blocks already scheduled, timers that are running, and meetings on the user's other \
            calendars where Cadence has been told of them.

            The whole range is searched, nights included. Say the hours you mean with not_before and not_after, \
            which apply to every day and not only the first.
            """,
        "task_untag": "The tag itself stays, on whatever else has it.",
    ]

    static var instructions: String {
        """
        Cadence is the user's own task list and time-blocked calendar. A task has one day and at most one time \
        block, and a scheduled task's estimate is its block's length.

        Times without a zone are the user's own (\(TimeZone.current.identifier)), and every answer says what time \
        it is now, so work out "tomorrow" from that. Tasks are named by the 8-character id the tools print; look \
        one up before changing it. A project has to exist already; a tag is created by using it. Nothing here \
        deletes a task: to drop one, use task_edit with status cancelled. Something done again and again is one task \
        with a repeat, not one for each time: finishing it, or cancelling it to skip one, files the next. "busy" is time taken by meetings on the \
        user's other calendars, which are not described.
        """
    }

    // MARK: - Tools as the protocol describes them

    private static func describe(_ tool: Tool) -> JSONValue {
        let command = tool.command
        var properties: [(String, JSONValue)] = []
        var required: [JSONValue] = []
        for argument in command.arguments {
            let name = property(argument)
            properties.append((name, schema(of: argument)))
            if argument.isRequired { required.append(.string(name)) }
        }
        return .object([
            ("name", .string(tool.name)),
            ("title", .string(tool.title)),
            ("description", .string([command.summary, instead[tool.name] ?? command.discussion]
                .compactMap { $0.map(spoken) }.joined(separator: "\n\n"))),
            ("inputSchema", .object([
                ("type", .string("object")),
                ("properties", .object(properties)),
                ("required", .array(required)),
                ("additionalProperties", .bool(false))
            ])),
            ("annotations", .object([
                ("title", .string(tool.title)),
                ("readOnlyHint", .bool(tool.reads)),
                ("destructiveHint", .bool(tool.overwrites)),
                ("openWorldHint", .bool(false))
            ]))
        ])
    }

    private static func property(_ argument: ArgSpec) -> String {
        argument.name.replacingOccurrences(of: "-", with: "_")
    }

    /// A list where a shell would take several words, except that a text is a
    /// text: nobody passing one through JSON wants to split it at the spaces.
    private static func isList(_ argument: ArgSpec) -> Bool {
        argument.isRepeatable && argument.name != "text"
    }

    private static func schema(of argument: ArgSpec) -> JSONValue {
        var about = spoken(argument.summary)
        if let value = argument.defaultValue { about += " Default: \(value)." }
        if argument.placeholder == "when" { about += " " + When.grammar }
        if argument.kind == .flag { return .object([("type", .string("boolean")), ("description", .string(about))]) }
        var one: [(String, JSONValue)] = [("type", .string("string"))]
        if let choices = argument.choices { one.append(("enum", .array(choices.map { .string($0) }))) }
        if isList(argument) {
            return .object([("type", .string("array")), ("items", .object(one)), ("description", .string(about))])
        }
        if argument.placeholder == "n" { one = [("type", .string("integer"))] }
        return .object(one + [("description", .string(about))])
    }

    /// The help is written for a shell. `cadence task list` is a tool called
    /// `task_list` here, and `--not-before` an argument called `not_before`.
    static func spoken(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "-* flags", with: "_* arguments")
        // The longest first, or `timer stop-all` is `timer_stop` and a bit.
        for command in CommandTree.root.runnable.sorted(by: { $0.displayPath.count > $1.displayPath.count }) {
            let name = command.path.joined(separator: "_").replacingOccurrences(of: "-", with: "_")
            out = out.replacingOccurrences(of: "`cadence \(command.displayPath)", with: "`\(name)")
            if command.path.count > 1 { out = out.replacingOccurrences(of: "`\(command.displayPath)", with: "`\(name)") }
        }
        guard let flag = try? NSRegularExpression(pattern: "--([a-z]+(?:-[a-z]+)*)") else { return out }
        for match in flag.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let whole = Range(match.range, in: out), let name = Range(match.range(at: 1), in: out) else { continue }
            out.replaceSubrange(whole, with: out[name].replacingOccurrences(of: "-", with: "_"))
        }
        return out
    }

    // MARK: - Calling one

    private static func call(_ tool: Tool, _ given: JSONValue?, _ context: CLIContext) -> JSONValue {
        do {
            let invocation = try Invocation(
                words(for: tool, given), spec: tool.command, globals: GlobalOptions(json: true, now: context.now)
            )
            let result = try tool.command.run!(invocation, context)
            let answer = tidy(result.json, isTop: true).compact()
            // About what the smaller of the readers will take in one go.
            guard answer.utf8.count <= 90_000 else {
                return said(["That is too much to answer with at once. Ask for less: a limit, a search, or a shorter range."], isError: true)
            }
            return said([answer, clock(context)], isError: false)
        } catch let error as CLIError {
            return said([([error.message] + [error.hint].compactMap { $0 }).map(spoken).joined(separator: "\n")], isError: true)
        } catch {
            return said([error.localizedDescription], isError: true)
        }
    }

    private static func said(_ parts: [String], isError: Bool) -> JSONValue {
        .object([
            ("content", .array(parts.map { .object([("type", .string("text")), ("text", .string($0))]) })),
            ("isError", .bool(isError))
        ])
    }

    /// The command line this amounts to. Each value is joined to its name and
    /// what is not named comes after `--`, so nothing in a title or a note can
    /// be read as an option.
    static func words(for tool: Tool, _ given: JSONValue?) throws -> [String] {
        var values: [String: JSONValue] = [:]
        switch given {
        case nil, .null: break
        case .object(let pairs): pairs.forEach { values[$0.0] = $0.1 }
        default: throw CLIError.usage("The arguments have to be an object.", hint: nil)
        }

        func texts(_ value: JSONValue, for name: String) throws -> [String] {
            switch value {
            case .string(let text): return [text]
            case .int(let number): return [String(number)]
            case .double(let number): return [number == number.rounded() ? String(Int(number)) : String(number)]
            case .array(let items): return try items.flatMap { try texts($0, for: name) }
            default: throw CLIError.usage("'\(name)' wants text.", hint: nil)
            }
        }

        var options: [String] = []
        var positionals: [String] = []
        for argument in tool.command.arguments {
            let name = property(argument)
            guard let value = values.removeValue(forKey: name), !value.isNull else { continue }
            switch argument.kind {
            case .flag:
                guard case .bool(let isOn) = value else { throw CLIError.usage("'\(name)' wants true or false.", hint: nil) }
                if isOn { options.append("--\(argument.name)") }
            case .option:
                options += try texts(value, for: name).map { "--\(argument.name)=\($0)" }
            case .positional:
                positionals += try texts(value, for: name)
            }
        }
        if let stray = values.keys.sorted().first {
            throw CLIError.usage(
                "\(tool.name) has no argument called '\(stray)'.",
                hint: "It takes: " + tool.command.arguments.map(property).joined(separator: ", ") + "."
            )
        }
        // Everything ever finished is a long list to have asked for by accident.
        if tool.name == "task_list", !options.contains(where: { $0.hasPrefix("--limit=") }) { options.append("--limit=100") }
        return options + ["--"] + positionals
    }

    // MARK: - Putting the answer

    /// The command's JSON with what is no use here left out — a colour, a
    /// link only the Mac opens, a second copy of a list — and times as the
    /// user would say them. A reader that has to turn UTC into the time of
    /// day gets it wrong often enough to matter.
    static func tidy(_ value: JSONValue, isTop: Bool = false) -> JSONValue {
        switch value {
        case .object(let pairs):
            let hasSections = isTop && pairs.contains { $0.0 == "sections" }
            return .object(pairs.compactMap { name, value in
                if value.isNull || ["fullId", "url", "colorHex"].contains(name) { return nil }
                if hasSections, name == "tasks" { return nil }
                return (name, tidy(value))
            })
        case .array(let items):
            return .array(items.map { tidy($0) })
        case .string(let text) where text.count == 20 && text.hasSuffix("Z"):
            return .string(ISO.formatter.date(from: text).map(here) ?? text)
        default:
            return value
        }
    }

    private static func here(_ date: Date) -> String { local.string(from: date) }

    private static let local: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter
    }()

    private static func clock(_ context: CLIContext) -> String {
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"
        return "Now: \(weekday.string(from: context.now)) \(here(context.now)), \(TimeZone.current.identifier)"
    }

    // MARK: - The protocol

    /// Two of them, under one name. Until 2025-11-25 a client began with
    /// `initialize` and was then on that version; from 2026-07-28 there is no
    /// beginning, and every request says which version it is. Claude uses both.
    static let modern = "2026-07-28"
    static let older = ["2025-11-25", "2025-06-18", "2025-03-26"]

    struct Answer {
        /// What it is over HTTP.
        var status: Int
        /// Nothing, when nothing was asked.
        var body: JSONValue?
    }

    private struct Fault: Error {
        var status: Int
        var code: Int
        var message: String
        var data: JSONValue?
    }

    /// - Parameters:
    ///   - header: What HTTP said as well as the message, by lower-case name.
    ///     Nil where there is no HTTP.
    ///   - context: Made when a tool is called, and not before.
    static func answer(
        _ data: Data, header: ((String) -> String?)? = nil, context: () throws -> CLIContext
    ) -> Answer {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return fault(.init(status: 400, code: -32700, message: "Not JSON."), id: .null)
        }
        guard case .object = message, case .string(let method)? = message["method"] else {
            // An answer to something this never asks.
            if message["result"] != nil || message["error"] != nil { return Answer(status: 202, body: nil) }
            return fault(.init(status: 400, code: -32600, message: "One request at a time, with a method."), id: .null)
        }
        guard let id = message["id"], !id.isNull else { return Answer(status: 202, body: nil) }

        let params = message["params"]
        let meta = params?["_meta"]
        let said = header?("mcp-protocol-version")
        var isModern = method == "server/discover" || said == modern
        if meta?["io.modelcontextprotocol/protocolVersion"] != nil { isModern = true }

        do {
            if isModern {
                try checkModern(method: method, params: params, header: header)
            } else if let said, !older.contains(said) {
                throw unsupported(said)
            }
            var result: [(String, JSONValue)]
            switch method {
            case "server/discover":
                result = [
                    ("supportedVersions", .array([.string(modern)])),
                    ("capabilities", .object([("tools", .object([]))])),
                    ("instructions", .string(instructions)),
                    ("ttlMs", .int(300_000)), ("cacheScope", .string("private"))
                ]
            case "initialize" where !isModern:
                var version = older[0]
                if case .string(let wanted)? = params?["protocolVersion"], older.contains(wanted) { version = wanted }
                result = [
                    ("protocolVersion", .string(version)),
                    ("capabilities", .object([("tools", .object([]))])),
                    ("serverInfo", about),
                    ("instructions", .string(instructions))
                ]
            case "ping" where !isModern:
                result = []
            case "tools/list":
                result = [("tools", .array(tools.map(describe)))]
                if isModern { result += [("ttlMs", .int(300_000)), ("cacheScope", .string("private"))] }
            case "tools/call":
                guard case .string(let name)? = params?["name"], let tool = tools.first(where: { $0.name == name }) else {
                    throw Fault(status: isModern ? 400 : 200, code: -32602, message: "There is no such tool.")
                }
                guard case .object(let pairs) = call(tool, params?["arguments"], try context()) else { result = []; break }
                result = pairs
            default:
                throw Fault(status: isModern ? 404 : 200, code: -32601, message: "No method called \(method.prefix(60)).")
            }
            if isModern {
                result.insert(("resultType", .string("complete")), at: 0)
                result.append(("_meta", .object([("io.modelcontextprotocol/serverInfo", about)])))
            }
            return Answer(status: 200, body: .object([("jsonrpc", .string("2.0")), ("id", id), ("result", .object(result))]))
        } catch let problem as Fault {
            return fault(problem, id: id)
        } catch {
            let why = (error as? CLIError)?.message ?? error.localizedDescription
            return fault(.init(status: 200, code: -32603, message: why), id: id)
        }
    }

    private static var about: JSONValue {
        .object([("name", .string("cadence")), ("title", .string("Cadence")), ("version", .string(Version.current))])
    }

    /// The new version repeats itself in the headers, so that something in
    /// between can read one without the other, and wants the two compared.
    private static func checkModern(method: String, params: JSONValue?, header: ((String) -> String?)?) throws {
        let meta = params?["_meta"]
        var version: String?
        if case .string(let text)? = meta?["io.modelcontextprotocol/protocolVersion"] { version = text }
        if let header {
            func compare(_ name: String, _ expected: String) throws {
                guard let said = header(name.lowercased()), decoded(said) == expected else {
                    throw Fault(status: 400, code: -32020, message: "The \(name) header does not match the request.")
                }
            }
            if let version { try compare("MCP-Protocol-Version", version) }
            if version == modern {
                try compare("Mcp-Method", method)
                if method == "tools/call", case .string(let name)? = params?["name"] { try compare("Mcp-Name", name) }
            }
        }
        guard let version else {
            throw Fault(status: 400, code: -32602, message: "The request does not say which version it is.")
        }
        guard version == modern else { throw unsupported(version) }
        guard case .object? = meta?["io.modelcontextprotocol/clientCapabilities"] else {
            throw Fault(status: 400, code: -32602, message: "The request does not say what the client can do.")
        }
    }

    private static func decoded(_ value: String) -> String {
        guard value.hasPrefix("=?base64?"), value.hasSuffix("?="), value.count > 11,
              let data = Data(base64Encoded: String(value.dropFirst(9).dropLast(2))) else { return value }
        return String(decoding: data, as: UTF8.self)
    }

    private static func unsupported(_ version: String) -> Fault {
        Fault(status: 400, code: -32022, message: "Unsupported protocol version.", data: .object([
            ("supported", .array(([modern] + older).map { .string($0) })), ("requested", .string(String(version.prefix(40))))
        ]))
    }

    private static func fault(_ fault: Fault, id: JSONValue) -> Answer {
        var error: [(String, JSONValue)] = [("code", .int(fault.code)), ("message", .string(fault.message))]
        if let data = fault.data { error.append(("data", data)) }
        return Answer(status: fault.status, body: .object([
            ("jsonrpc", .string("2.0")), ("id", id), ("error", .object(error))
        ]))
    }

    // MARK: - Without a network

    static var spec: CommandSpec {
        CommandSpec(
            path: ["mcp"],
            summary: "Serve Cadence to a program on this machine that speaks MCP.",
            discussion: """
                For an AI that cannot run a command itself but can start one \
                and talk to it, such as a desktop app. It is started by that \
                program and not by hand: put `cadence` as the command and \
                `mcp` as its argument. An agent with a shell is better served \
                by the other commands, which are the same thing with less in \
                between.

                Reads one message a line from standard input and answers on \
                standard output, until the input ends. No port is opened. \
                Offers everything except deleting for good and the settings.
                """,
            examples: ["claude mcp add cadence -- cadence mcp"],
            run: { arguments, first in
                while let line = readLine() {
                    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                    let answer = answer(Data(line.utf8)) {
                        // This may be left running for days: it is now when
                        // it is asked, not when it was started.
                        let context = CLIContext(
                            now: Date(), databasePath: arguments.globals.databasePath, database: try first.database()
                        )
                        context.meetings = first.meetings
                        return context
                    }
                    if let body = answer.body {
                        FileHandle.standardOutput.write(Data((body.compact() + "\n").utf8))
                    }
                }
                exit(0)
            }
        )
    }
}
