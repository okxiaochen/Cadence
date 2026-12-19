import Foundation

/// What a command produces: the JSON an agent reads, and the lines a person
/// reads. Both come from the same call, so `--json` can never show a different
/// outcome from the default output.
struct CLIResult {
    var json: JSONValue
    var text: String

    init(json: JSONValue, text: String) {
        self.json = json
        self.text = text
    }

    static func message(_ text: String, _ extra: [(String, JSONValue)] = []) -> CLIResult {
        CLIResult(json: .object([("ok", .bool(true)), ("message", .string(text))] + extra), text: text)
    }
}

enum CLIError: Error {
    /// The command line was wrong — exit 2, the shell convention for misuse,
    /// so a wrapper script can tell "you asked wrongly" from "it did not work".
    case usage(String, hint: String?)
    /// The command was understood and could not be carried out — exit 1.
    case failure(String, hint: String?)

    var message: String {
        switch self {
        case .usage(let message, _), .failure(let message, _): return message
        }
    }

    var hint: String? {
        switch self {
        case .usage(_, let hint), .failure(_, let hint): return hint
        }
    }

    var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .failure: return 1
        }
    }
}

/// One command, declared as data.
struct CommandSpec {
    var path: [String]
    var summary: String
    /// The paragraph `--help` prints under the usage line: the behaviour that
    /// is not obvious from the summary, and the invariant it maintains.
    var discussion: String?
    var arguments: [ArgSpec] = []
    var examples: [String] = []
    /// Nil on a group — `cadence task` on its own lists its subcommands.
    var run: ((Invocation, CLIContext) throws -> CLIResult)?
    var children: [CommandSpec] = []

    var displayPath: String { path.joined(separator: " ") }

    var usageLine: String {
        var parts = ["cadence"]
        if !displayPath.isEmpty { parts.append(displayPath) }
        if run == nil && !children.isEmpty { parts.append("<subcommand>") }
        parts.append(contentsOf: arguments.map(\.usage))
        return parts.joined(separator: " ")
    }

    func child(_ name: String) -> CommandSpec? {
        children.first { $0.path.last == name }
    }

    /// Every runnable command at or below this one, depth first.
    var runnable: [CommandSpec] {
        (run == nil ? [] : [self]) + children.flatMap(\.runnable)
    }
}

// MARK: - Help

extension CommandSpec {
    func helpText() -> String {
        var lines: [String] = []
        lines.append(summary)
        lines.append("")
        lines.append("USAGE")
        lines.append("  " + usageLine)

        if let discussion {
            lines.append("")
            lines.append(contentsOf: Self.wrap(discussion, width: 76, indent: "  "))
        }

        if !children.isEmpty {
            lines.append("")
            lines.append("SUBCOMMANDS")
            let width = children.map { ($0.path.last ?? "").count }.max() ?? 0
            for child in children {
                let name = child.path.last ?? ""
                lines.append("  " + name.padding(toLength: max(width, name.count), withPad: " ", startingAt: 0)
                    + "  " + child.summary)
            }
        }

        let positionals = arguments.filter { $0.kind == .positional }
        let options = arguments.filter { $0.kind != .positional }
        for (heading, group) in [("ARGUMENTS", positionals), ("OPTIONS", options)] {
            guard !group.isEmpty else { continue }
            lines.append("")
            lines.append(heading)
            let width = group.map(\.label.count).max() ?? 0
            for argument in group {
                var summary = argument.summary
                if let choices = argument.choices {
                    summary += " (\(choices.joined(separator: "|")))"
                }
                if let value = argument.defaultValue { summary += " [default: \(value)]" }
                lines.append("  " + argument.label.padding(
                    toLength: max(width, argument.label.count), withPad: " ", startingAt: 0
                ) + "  " + summary)
            }
        }

        if !examples.isEmpty {
            lines.append("")
            lines.append("EXAMPLES")
            lines.append(contentsOf: examples.map { "  " + $0 })
        }

        if path.isEmpty {
            lines.append("")
            lines.append("GLOBAL OPTIONS")
            let width = GlobalOptions.specs.map(\.label.count).max() ?? 0
            for argument in GlobalOptions.specs {
                lines.append("  " + argument.label.padding(
                    toLength: max(width, argument.label.count), withPad: " ", startingAt: 0
                ) + "  " + argument.summary)
            }
            lines.append("")
            lines.append("Run `cadence schema` for the whole command surface as JSON.")
        }

        return lines.joined(separator: "\n")
    }

    /// Wraps prose to a terminal width.
    ///
    /// The discussions are written as Swift multi-line strings with `\`
    /// continuations, which join into one long line — readable in the source
    /// and unreadable in a terminal. Wrapping here rather than hard-wrapping
    /// the literals keeps `cadence schema` emitting one clean paragraph per
    /// command instead of text full of newlines a model has to undo.
    static func wrap(_ text: String, width: Int, indent: String) -> [String] {
        var out: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            let words = paragraph.split(separator: " ", omittingEmptySubsequences: true)
            guard !words.isEmpty else { out.append(""); continue }
            var line = indent
            for word in words {
                if line.count > indent.count, line.count + 1 + word.count > width {
                    out.append(line)
                    line = indent
                }
                if line.count > indent.count { line += " " }
                line += word
            }
            out.append(line)
        }
        return out
    }

    /// The machine-readable form of exactly what `--help` prints.
    var schemaJSON: JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("path", .array(path.map { .string($0) })),
            ("command", .string("cadence " + displayPath)),
            ("summary", .string(summary)),
            ("usage", .string(usageLine))
        ]
        if let discussion { pairs.append(("discussion", .string(discussion))) }
        pairs.append(("arguments", .array(arguments.map(\.json))))
        if !examples.isEmpty {
            pairs.append(("examples", .array(examples.map { .string($0) })))
        }
        return .object(pairs)
    }
}
