import Foundation
import ShizumiLocalization

/// A JSON document as a value. Tool arguments and tool schemas travel in this form, so they can be
/// validated before anything reads them.
public enum JSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        // Whole numbers are written without a fraction, so an integer stays an integer on the wire.
        case .number(let value):
            if let whole = Int(exactly: value) { try container.encode(whole) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Parses JSON text. Nil when the text is not JSON: the caller treats that as invalid output.
    public init?(text: String) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return nil }
        self = value
    }

    /// Compact JSON with sorted keys, so the same value always gives the same text.
    public var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let members) = self { members[key] } else { nil }
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var double: Double? { if case .number(let value) = self { value } else { nil } }
    public var int: Int? { if case .number(let value) = self { Int(exactly: value) } else { nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    public var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// Builders for the subset of JSON Schema the tools use: closed objects with typed, bounded fields.
public enum Schema {
    public static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        [
            "type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string)),
            "additionalProperties": false,
        ]
    }

    public static func string(_ description: String, oneOf values: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "string", "description": .string(description)]
        if !values.isEmpty { schema["enum"] = .array(values.map(JSONValue.string)) }
        return .object(schema)
    }

    public static func integer(_ description: String, in range: ClosedRange<Int>? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "integer", "description": .string(description)]
        if let range {
            schema["minimum"] = .number(Double(range.lowerBound))
            schema["maximum"] = .number(Double(range.upperBound))
        }
        return .object(schema)
    }

    public static func array(of items: JSONValue, _ description: String, max: Int = 50) -> JSONValue {
        ["type": "array", "description": .string(description), "items": items, "maxItems": .number(Double(max))]
    }
}

/// Checks a value against a schema built with `Schema`. Returns what is wrong, in words the model can
/// act on in its one repair attempt; an empty list means the value is valid.
public enum SchemaValidator {
    public static func errors(in value: JSONValue, against schema: JSONValue, at path: String = "") -> [String] {
        let place = path.isEmpty ? L("valor") : path
        if let allowed = schema["enum"]?.array, !allowed.contains(value) {
            return ["\(place): fora dos valores aceitos (\(allowed.compactMap(\.string).joined(separator: ", ")))"]
        }
        switch schema["type"]?.string {
        case "object":
            guard let members = value.object else { return ["\(place): esperado um objeto"] }
            let properties = schema["properties"]?.object ?? [:]
            var found: [String] = []
            for name in schema["required"]?.array?.compactMap(\.string) ?? [] where members[name] == nil {
                found.append(L("{1}: campo obrigatório ausente", path.isEmpty ? name : "\(path).\(name)"))
            }
            for (name, member) in members.sorted(by: { $0.key < $1.key }) {
                let inner = path.isEmpty ? name : "\(path).\(name)"
                if let property = properties[name] {
                    found += errors(in: member, against: property, at: inner)
                } else if schema["additionalProperties"] == .bool(false) {
                    found.append(L("{1}: campo desconhecido", inner))
                }
            }
            return found
        case "array":
            guard let items = value.array else { return ["\(place): esperada uma lista"] }
            if let max = schema["maxItems"]?.int, items.count > max { return ["\(place): mais de \(max) itens"] }
            guard let itemSchema = schema["items"] else { return [] }
            return items.enumerated().flatMap { errors(in: $1, against: itemSchema, at: "\(place)[\($0)]") }
        case "string":
            return value.string == nil ? ["\(place): esperado um texto"] : []
        case "integer":
            guard let number = value.int else { return ["\(place): esperado um número inteiro"] }
            if let minimum = schema["minimum"]?.int, number < minimum { return ["\(place): menor que \(minimum)"] }
            if let maximum = schema["maximum"]?.int, number > maximum { return ["\(place): maior que \(maximum)"] }
            return []
        case "boolean":
            return value.bool == nil ? ["\(place): esperado verdadeiro ou falso"] : []
        default:
            return []
        }
    }
}
