import Foundation

struct UserError: Error, Equatable, Sendable {
    private let scope: Scope
    private(set) var kind: Kind
    private let reason: String?
    private let underlying: Underlying?

    init(
        scope: Scope,
        kind: Kind,
        reason: String? = nil,
        underlying: Error? = nil
    ) {
        self.scope = scope
        self.kind = kind
        self.reason = Self.normalizedReason(reason)
        self.underlying = Self.normalizedUnderlying(from: underlying)
    }

    var message: String {
        switch (scope, kind, reason) {
        case let (.llm, .requestFailed, reason?) where reason.isEmpty == false:
            return "LLM request failed. \(reason)"
        default:
            let base = kind.defaultMessage(for: scope)
            guard let reason else { return base }
            return "\(base) \(reason)"
        }
    }

    var underlyingDescription: String? {
        underlying?.description
    }

    func encode(
        prettyPrinted: Bool = false,
        sortedKeys: Bool = true
    ) throws -> Data {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting.insert(.prettyPrinted)
        }
        if sortedKeys {
            encoder.outputFormatting.insert(.sortedKeys)
        }
        return try encoder.encode(transport)
    }

    static func decode(from data: Data) throws -> UserError {
        let decoder = JSONDecoder()
        let transport = try decoder.decode(Transport.self, from: data)
        return makeNormalized(
            scope: transport.scope,
            kind: transport.kind,
            reason: transport.reason,
            underlying: transport.underlying
        )
    }
}


private extension UserError {
    init(
        normalizedScope scope: Scope,
        kind: Kind,
        reason: String?,
        underlying: Underlying?
    ) {
        self.scope = scope
        self.kind = kind
        self.reason = Self.normalizedReason(reason)
        self.underlying = underlying
    }

    struct Underlying: Equatable, Codable, Sendable {
        let domain: String
        let code: Int
        let description: String
    }
    struct Transport: Equatable, Codable, Sendable {
        let scope: Scope
        let kind: Kind
        let reason: String?
        let underlying: Underlying?
    }

    var transport: Transport {
        Transport(
            scope: scope,
            kind: kind,
            reason: reason,
            underlying: underlying
        )
    }

    static func normalizedReason(_ reason: String?) -> String? {
        guard let reason else { return nil }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedUnderlying(from error: Error?) -> Underlying? {
        guard let error else { return nil }

        if let userError = error as? UserError {
            return userError.underlying
        }

        return Underlying(error)
    }

    static func makeNormalized(
        scope: Scope,
        kind: Kind,
        reason: String?,
        underlying: Underlying?
    ) -> UserError {
        UserError(
            normalizedScope: scope,
            kind: kind,
            reason: reason,
            underlying: underlying
        )
    }
}

private extension UserError.Underlying {
    init(_ error: Error) {
        let nsError = error as NSError
        self.domain = nsError.domain
        self.code = nsError.code
        self.description = String(describing: error)
    }
}
