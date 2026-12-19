import Foundation

/// A JSON value inside a backup. A value type of our own (instead of `JSONSerialization`'s `Any`)
/// keeps numbers, booleans and object key order deterministic, so a backup's SHA-256 checksum is
/// identical every time it is written or checked.
enum BackupValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([BackupValue])
    case object([String: BackupValue])

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([BackupValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: BackupValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let value):
            var container = encoder.unkeyedContainer()
            for item in value { try container.encode(item) }
        case .object(let value):
            // Keys are written in sorted order; canonical encoders (`.sortedKeys`) keep it that way.
            var container = encoder.container(keyedBy: Key.self)
            for key in value.keys.sorted() {
                try container.encode(value[key]!, forKey: Key(key))
            }
        }
    }

    var objectValue: [String: BackupValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [BackupValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    /// Whole numbers only; nil for fractions, NaN and values outside the exact integer range.
    var intValue: Int? {
        guard case .number(let value) = self, value.isFinite, value == value.rounded(), abs(value) <= 9_007_199_254_740_992 else { return nil }
        return Int(value)
    }

    subscript(key: String) -> BackupValue? { objectValue?[key] }

    /// A value decoded from JSON text produced by `JSONEncoder` or this type's own encoder.
    static func decode(from data: Data) throws -> BackupValue {
        try JSONDecoder().decode(BackupValue.self, from: data)
    }

    /// Canonical bytes: sorted keys, unescaped slashes, no formatting whitespace.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
