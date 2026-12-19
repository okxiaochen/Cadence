import Foundation

/// One argument a command accepts, declared once and used three ways: to parse
/// it, to print it in `--help`, and to publish it from `cadence schema`.
///
/// That is the whole reason this is data rather than a `switch` in each
/// command. A help text written by hand beside a parser written by hand is two
/// descriptions of one thing, and the one nobody runs is the one that goes
/// stale — which for a tool whose whole job is to be driven by an agent reading
/// its own documentation is not a cosmetic problem.
struct ArgSpec {
    enum Kind: String {
        /// `cadence task show <id>`
        case positional
        /// `--project <name>` — takes a value.
        case option
        /// `--json` — presence is the value.
        case flag
    }

    var name: String
    var kind: Kind
    var summary: String
    /// What the value is called in help: `<name>`, `<when>`, `<duration>`.
    var placeholder: String?
    var isRequired = false
    /// May be given more than once; the values accumulate.
    var isRepeatable = false
    /// The accepted values, when there is a closed set of them.
    var choices: [String]?
    var defaultValue: String?

    static func positional(
        _ name: String,
        _ summary: String,
        required: Bool = true,
        repeatable: Bool = false,
        choices: [String]? = nil
    ) -> ArgSpec {
        ArgSpec(
            name: name,
            kind: .positional,
            summary: summary,
            placeholder: nil,
            isRequired: required,
            isRepeatable: repeatable,
            choices: choices
        )
    }

    static func option(
        _ name: String,
        _ placeholder: String,
        _ summary: String,
        required: Bool = false,
        repeatable: Bool = false,
        choices: [String]? = nil,
        default defaultValue: String? = nil
    ) -> ArgSpec {
        ArgSpec(
            name: name,
            kind: .option,
            summary: summary,
            placeholder: placeholder,
            isRequired: required,
            isRepeatable: repeatable,
            choices: choices,
            defaultValue: defaultValue
        )
    }

    static func flag(_ name: String, _ summary: String) -> ArgSpec {
        ArgSpec(name: name, kind: .flag, summary: summary, placeholder: nil)
    }

    /// How it appears in a usage line.
    var usage: String {
        switch kind {
        case .positional:
            let core = "<\(name)>" + (isRepeatable ? "..." : "")
            return isRequired ? core : "[\(core)]"
        case .option:
            let core = "--\(name) <\(placeholder ?? "value")>"
            return isRequired ? core : "[\(core)]"
        case .flag:
            return "[--\(name)]"
        }
    }

    /// How it appears in the options list.
    var label: String {
        switch kind {
        case .positional: return "<\(name)>"
        case .option: return "--\(name) <\(placeholder ?? "value")>"
        case .flag: return "--\(name)"
        }
    }

    var json: JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("name", .string(kind == .positional ? name : "--\(name)")),
            ("kind", .string(kind.rawValue)),
            ("summary", .string(summary)),
            ("required", .bool(isRequired)),
            ("repeatable", .bool(isRepeatable))
        ]
        if let placeholder { pairs.append(("value", .string(placeholder))) }
        if let choices { pairs.append(("choices", .array(choices.map { .string($0) }))) }
        if let defaultValue { pairs.append(("default", .string(defaultValue))) }
        return .object(pairs)
    }
}

// MARK: - Parsing

/// A parsed command line, checked against the command's `ArgSpec`s.
struct Invocation {
    private var options: [String: [String]] = [:]
    private var flags: Set<String> = []
    private(set) var positionals: [String] = []

    let spec: CommandSpec
    let globals: GlobalOptions

    /// Parses `arguments` — everything after the command path — against `spec`.
    ///
    /// Unknown options are an error rather than being ignored. A typo an agent
    /// cannot see is a task filed with the wrong date and no sign of it.
    init(_ arguments: [String], spec: CommandSpec, globals: GlobalOptions) throws {
        self.spec = spec
        self.globals = globals

        let byName = Dictionary(uniqueKeysWithValues: spec.arguments
            .filter { $0.kind != .positional }
            .map { ($0.name, $0) })
        let positionalSpecs = spec.arguments.filter { $0.kind == .positional }

        var index = 0
        var stopParsingOptions = false
        while index < arguments.count {
            let argument = arguments[index]
            index += 1

            if argument == "--" { stopParsingOptions = true; continue }

            guard !stopParsingOptions, argument.hasPrefix("--"), argument.count > 2 else {
                positionals.append(argument)
                continue
            }

            // `--key=value` as well as `--key value`; agents produce both.
            var name = String(argument.dropFirst(2))
            var inlineValue: String?
            if let equals = name.firstIndex(of: "=") {
                inlineValue = String(name[name.index(after: equals)...])
                name = String(name[..<equals])
            }

            guard let matched = byName[name] else {
                throw CLIError.usage(
                    "Unknown option --\(name) for `\(spec.displayPath)`.",
                    hint: Self.nearest(name, among: Array(byName.keys)).map {
                        "Did you mean --\($0)?"
                    } ?? "Run `cadence \(spec.displayPath) --help`."
                )
            }

            switch matched.kind {
            case .flag:
                if let inlineValue, inlineValue != "true" {
                    throw CLIError.usage("--\(name) is a flag and takes no value.", hint: nil)
                }
                flags.insert(name)
            case .option:
                let value: String
                if let inlineValue {
                    value = inlineValue
                } else {
                    guard index < arguments.count else {
                        throw CLIError.usage("--\(name) needs a value.", hint: matched.summary)
                    }
                    value = arguments[index]
                    index += 1
                }
                if !matched.isRepeatable, options[name] != nil {
                    throw CLIError.usage("--\(name) was given more than once.", hint: nil)
                }
                options[name, default: []].append(value)
            case .positional:
                break
            }
        }

        try validate(positionalSpecs: positionalSpecs, byName: byName)
    }

    private func validate(positionalSpecs: [ArgSpec], byName: [String: ArgSpec]) throws {
        let requiredCount = positionalSpecs.filter(\.isRequired).count
        if positionals.count < requiredCount {
            let missing = positionalSpecs[positionals.count...].filter(\.isRequired)
            throw CLIError.usage(
                "`\(spec.displayPath)` needs \(missing.map { "<\($0.name)>" }.joined(separator: " ")).",
                hint: spec.usageLine
            )
        }
        let takesExtra = positionalSpecs.last?.isRepeatable ?? false
        if !takesExtra && positionals.count > positionalSpecs.count {
            throw CLIError.usage(
                "`\(spec.displayPath)` takes \(positionalSpecs.count) argument(s), "
                    + "got \(positionals.count).",
                hint: spec.usageLine
            )
        }

        for (name, values) in options {
            guard let matched = byName[name], let choices = matched.choices else { continue }
            for value in values where !choices.contains(value) {
                throw CLIError.usage(
                    "--\(name) does not accept '\(value)'.",
                    hint: "One of: \(choices.joined(separator: ", "))."
                )
            }
        }
        for matched in byName.values where matched.isRequired {
            guard options[matched.name] == nil else { continue }
            throw CLIError.usage("--\(matched.name) is required.", hint: matched.summary)
        }
    }

    // MARK: - Reading

    func flag(_ name: String) -> Bool { flags.contains(name) }
    func string(_ name: String) -> String? { options[name]?.last }
    func strings(_ name: String) -> [String] { options[name] ?? [] }
    func has(_ name: String) -> Bool { options[name] != nil || flags.contains(name) }

    func positional(_ index: Int) -> String? {
        positionals.indices.contains(index) ? positionals[index] : nil
    }

    func int(_ name: String) throws -> Int? {
        guard let raw = string(name) else { return nil }
        guard let value = Int(raw) else {
            throw CLIError.usage("--\(name) wants a whole number, got '\(raw)'.", hint: nil)
        }
        return value
    }

    /// `45m`, `1h30`, `90` → minutes, using the same grammar as `~45m` in a
    /// capture string so one duration is written one way everywhere.
    func minutes(_ name: String) throws -> Int? {
        guard let raw = string(name) else { return nil }
        guard let value = CaptureParser.minutes(from: raw) else {
            throw CLIError.usage(
                "--\(name) wants a duration, got '\(raw)'.",
                hint: "Try 45m, 1h30, 2h or a plain number of minutes."
            )
        }
        return value
    }

    private static func nearest(_ name: String, among candidates: [String]) -> String? {
        candidates
            .map { ($0, Self.distance(name, $0)) }
            .filter { $0.1 <= max(2, name.count / 3) }
            .min { $0.1 < $1.1 }?.0
    }

    /// Levenshtein, for "did you mean".
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : min(previous[j - 1], previous[j], current[j - 1]) + 1
            }
            previous = current
        }
        return previous[b.count]
    }
}

/// Options every command accepts, stripped before the command path is read.
struct GlobalOptions {
    var json = false
    var databasePath: String?
    var now = Date()
    var wantsHelp = false
    var wantsVersion = false

    static let specs: [ArgSpec] = [
        .flag("json", "Emit JSON. This is the contract; the plain text is not."),
        .option("db", "path", "Use this database instead of the app's."),
        .option("now", "when", "Treat this moment as now. For tests and for replaying a plan."),
        .flag("help", "Show usage for the command."),
        .flag("version", "Print the version and exit.")
    ]
}
