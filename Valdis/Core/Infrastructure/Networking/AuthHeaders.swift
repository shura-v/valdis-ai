//
//  AuthHeaders.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

enum HTTPAuth {
    /// Accepts either raw token or string prefixed with "Bearer "; returns nil if empty after trimming.
    static func normalizeBearer(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("bearer ") {
            let val = String(trimmed.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
            return val.isEmpty ? nil : val
        }
        return trimmed
    }

    /// Builds Authorization header for Bearer token if present.
    static func bearerHeader(from raw: String?) -> (field: String, value: String)? {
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
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return .none }
            let token = HTTPAuth.normalizeBearer(trimmed) ?? trimmed
            guard token.isEmpty == false else { return .none }
            return .bearer(token: token)
        case .bearerKeychain(let reference):
            guard reference.isEmpty == false else { return .none }
            guard let stored = try keychain.readToken(reference) else { return .none }
            let token = HTTPAuth.normalizeBearer(stored) ?? stored
            guard token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return .none }
            return .bearer(token: token)
        }
    }
}

enum ResolvedAuth: Equatable, Sendable {
    case none
    case bearer(token: String)

    var httpHeader: (name: String, value: String)? {
        switch self {
        case .none:
            return nil
        case .bearer(let token):
            return ("Authorization", "Bearer \(token)")
        }
    }
}
