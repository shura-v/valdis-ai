//
//  AuthHeaders.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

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
