import Foundation

struct ServerBackedEnvelope: Equatable, Sendable {
    var kind: ServerBackedKind
    var payload: Data

    init(kind: ServerBackedKind, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

extension ServerBackedEnvelope: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(ServerBackedKind.self, forKey: .type)

        let payloadDecoder = try container.superDecoder(forKey: .payload)
        let jsonValue = try JSONValue(from: payloadDecoder)
        self.payload = try jsonValue.encodedData()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)

        let payloadEncoder = container.superEncoder(forKey: .payload)
        let jsonValue = try JSONValue(data: payload)
        try jsonValue.encode(to: payloadEncoder)
    }
}
