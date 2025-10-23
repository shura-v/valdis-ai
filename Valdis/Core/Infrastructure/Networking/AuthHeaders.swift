//
//  AuthHeaders.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

typealias HTTPHeader = (name: String, value: String)

enum HTTPAuth {
    /// Accepts either raw token or string prefixed with "Bearer "; returns nil if empty after trimming.
    static func normalizeBearer(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let range = trimmed.range(of: "Bearer ", options: [.anchored, .caseInsensitive]) {
            let value = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return trimmed
    }

    /// Builds Authorization header for Bearer token if present.
    static func bearerHeader(from raw: String?) -> HTTPHeader? {
        guard let raw, let token = normalizeBearer(raw) else { return nil }
        return ("Authorization", "Bearer \(token)")
    }
}

struct KeychainClient: Sendable {
    var readToken: @Sendable (_ reference: String) throws -> String?
}

extension KeychainClient {
    static var live: KeychainClient {
        KeychainClient { reference in
            try SecretRepo.shared.get(for: reference)
        }
    }
}

enum AuthCredentials: Equatable, Sendable {
    case none
    case bearerInline(token: String)
    case bearerKeychain(ref: String)

    func resolved(using keychain: KeychainClient) throws -> ResolvedAuth {
        switch self {
        case .none:
            return .none
        case .bearerInline(let raw):
            guard let token = HTTPAuth.normalizeBearer(raw) else { return .none }
            return .bearer(token: token)
        case .bearerKeychain(let reference):
            guard reference.isEmpty == false else { return .none }
            guard let stored = try keychain.readToken(reference),
                  let token = HTTPAuth.normalizeBearer(stored) else { return .none }
            return .bearer(token: token)
        }
    }
}

enum ResolvedAuth: Equatable, Sendable {
    case none
    case bearer(token: String)

    var authorizationHeader: HTTPHeader? {
        switch self {
        case .none:
            return nil
        case .bearer(let token):
            return HTTPAuth.bearerHeader(from: token)
        }
    }
}
