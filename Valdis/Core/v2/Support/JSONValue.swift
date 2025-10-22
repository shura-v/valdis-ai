import Foundation

// MARK: - JSONValue

/// A lightweight representation of arbitrary JSON values used by the server-backed codec.
/// Keeping the type `Sendable` and `Equatable` lets async pipelines compare payloads in tests
/// without downcasting to `Any`.
public enum JSONValue: Equatable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
}

// MARK: - Codable

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var result: [String: JSONValue] = [:]
            for key in container.allKeys {
                result[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
            }
            self = .object(result)
            return
        }

        if var arrayContainer = try? decoder.unkeyedContainer() {
            var result: [JSONValue] = []
            while arrayContainer.isAtEnd == false {
                result.append(try arrayContainer.decode(JSONValue.self))
            }
            self = .array(result)
            return
        }

        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let bool = try? single.decode(Bool.self) {
            self = .bool(bool)
        } else if let string = try? single.decode(String.self) {
            self = .string(string)
        } else if let int = try? single.decode(Int.self) {
            self = .number(Double(int))
        } else if let double = try? single.decode(Double.self) {
            self = .number(double)
        } else {
            throw DecodingError.dataCorruptedError(
                in: single,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case let .object(dictionary):
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            for (key, value) in dictionary {
                try container.encode(value, forKey: DynamicCodingKey(stringValue: key))
            }
        case let .array(values):
            var container = encoder.unkeyedContainer()
            for value in values {
                try container.encode(value)
            }
        case let .string(value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case let .number(value):
            var container = encoder.singleValueContainer()
            if value.rounded(.towardZero) == value {
                try container.encode(Int(value))
            } else {
                try container.encode(value)
            }
        case let .bool(value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        }
    }
}

// MARK: - DynamicCodingKey

private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
    }
}

// MARK: - Helpers

extension JSONValue {
    init(data: Data, decoder: JSONDecoder = ServerBackedJSON.makeDecoder()) throws {
        self = try decoder.decode(JSONValue.self, from: data)
    }

    func encodedData(encoder: JSONEncoder = ServerBackedJSON.makeEncoder()) throws -> Data {
        try encoder.encode(self)
    }
}
