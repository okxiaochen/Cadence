import Foundation

/// The CLI's output type.
///
/// Hand-rolled rather than `JSONSerialization` so object keys keep the order
/// they were written in. `--json` is the contract this tool offers an agent,
/// and a contract reads better when `id` and `title` come first and the
/// bookkeeping comes last; `JSONSerialization` would either sort the keys or
/// shuffle them with the dictionary's hash seed, which changes between runs.
indirect enum JSONValue {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([(String, JSONValue)])

    static func of(_ value: String?) -> JSONValue { value.map { .string($0) } ?? .null }
    static func of(_ value: Int?) -> JSONValue { value.map { .int($0) } ?? .null }
    static func of(_ value: Date?) -> JSONValue { value.map { .string(ISO.string($0)) } ?? .null }

    var isNull: Bool { if case .null = self { return true } else { return false } }

    func encoded(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        let inner = String(repeating: "  ", count: indent + 1)

        switch self {
        case .string(let text): return Self.quote(text)
        case .int(let value): return String(value)
        case .double(let value):
            return value == value.rounded() ? String(Int(value)) : String(value)
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"

        case .array(let items):
            guard !items.isEmpty else { return "[]" }
            let body = items.map { inner + $0.encoded(indent: indent + 1) }
            return "[\n" + body.joined(separator: ",\n") + "\n" + pad + "]"

        case .object(let pairs):
            guard !pairs.isEmpty else { return "{}" }
            let body = pairs.map { inner + Self.quote($0.0) + ": " + $0.1.encoded(indent: indent + 1) }
            return "{\n" + body.joined(separator: ",\n") + "\n" + pad + "}"
        }
    }

    /// On one line, for a program that sends one message a line and a reader
    /// that is charged for the spaces.
    func compact() -> String {
        switch self {
        case .array(let items): return "[" + items.map { $0.compact() }.joined(separator: ",") + "]"
        case .object(let pairs):
            return "{" + pairs.map { Self.quote($0.0) + ":" + $0.1.compact() }.joined(separator: ",") + "}"
        default: return encoded()
        }
    }

    subscript(_ key: String) -> JSONValue? {
        guard case .object(let pairs) = self else { return nil }
        return pairs.first { $0.0 == key }?.1
    }

    /// Escapes only what JSON requires. Notably *not* `/`, which
    /// `JSONSerialization` escapes by default and which turns every
    /// `cadence://show?id=…` in the output into `cadence:\/\/show?id=…`.
    private static func quote(_ text: String) -> String {
        var out = "\""
        for character in text.unicodeScalars {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if character.value < 0x20 {
                    out += String(format: "\\u%04x", character.value)
                } else {
                    out.unicodeScalars.append(character)
                }
            }
        }
        return out + "\""
    }
}

/// Coming in, the order of the keys is whatever the decoder made of it.
extension JSONValue: Decodable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        if let object = try? decoder.container(keyedBy: Key.self) {
            self = .object(try object.allKeys.map { ($0.stringValue, try object.decode(JSONValue.self, forKey: $0)) })
        } else if var array = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !array.isAtEnd { items.append(try array.decode(JSONValue.self)) }
            self = .array(items)
        } else {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
            else if let int = try? value.decode(Int.self) { self = .int(int) }
            else if let double = try? value.decode(Double.self) { self = .double(double) }
            else { self = .string(try value.decode(String.self)) }
        }
    }
}
