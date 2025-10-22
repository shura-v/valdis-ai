import Foundation

public struct ServerBackedEnvelope: Equatable, Sendable {
    public var kind: ServerBackedKind
    public var payload: Data

    public init(kind: ServerBackedKind, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

extension ServerBackedEnvelope: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(ServerBackedKind.self, forKey: .kind)

        let payloadDecoder = try container.superDecoder(forKey: .payload)
        let jsonValue = try JSONValue(from: payloadDecoder)
        self.payload = try jsonValue.encodedData()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)

        let payloadEncoder = container.superEncoder(forKey: .payload)
        let jsonValue = try JSONValue(data: payload)
        try jsonValue.encode(to: payloadEncoder)
    }
}
