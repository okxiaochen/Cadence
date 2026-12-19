import Foundation

/// Writing the answer out, and leaving with the right code.
///
/// Errors go to stderr even in `--json` mode, and the result to stdout. A
/// caller that reads only stdout — which is most of them — then never has to
/// tell an explanation apart from an answer.
enum Terminal {

    static func succeed(_ result: CLIResult, json: Bool) -> Never {
        write(json ? result.json.encoded() : result.text, to: .standardOutput)
        exit(0)
    }

    static func help(_ command: CommandSpec, json: Bool) -> Never {
        if json {
            // `--help --json` is an agent asking what this command takes, which
            // is the same question `schema` answers — so answer it the same way
            // rather than handing back a wall of formatted text in a string.
            let children = command.runnable.map(\.schemaJSON)
            write(JSONValue.object([
                ("command", .string(("cadence " + command.displayPath).trimmingCharacters(in: .whitespaces))),
                ("summary", .string(command.summary)),
                ("commands", .array(children))
            ]).encoded(), to: .standardOutput)
        } else {
            write(command.helpText(), to: .standardOutput)
        }
        exit(0)
    }

    static func fail(_ error: CLIError, json: Bool) -> Never {
        if json {
            var pairs: [(String, JSONValue)] = [
                ("ok", .bool(false)),
                ("error", .string(error.message))
            ]
            if let hint = error.hint { pairs.append(("hint", .string(hint))) }
            pairs.append(("exitCode", .int(Int(error.exitCode))))
            write(JSONValue.object(pairs).encoded(), to: .standardError)
        } else {
            write("error: " + error.message, to: .standardError)
            if let hint = error.hint { write(hint, to: .standardError) }
        }
        exit(error.exitCode)
    }

    private enum Stream {
        case standardOutput, standardError

        var handle: FileHandle {
            switch self {
            case .standardOutput: return .standardOutput
            case .standardError: return .standardError
            }
        }
    }

    private static func write(_ text: String, to stream: Stream) {
        guard var data = text.data(using: .utf8) else { return }
        if !text.hasSuffix("\n") { data.append(0x0A) }
        stream.handle.write(data)
    }
}
