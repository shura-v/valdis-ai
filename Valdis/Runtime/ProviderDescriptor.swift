//
//  ProviderDescriptor.swift
//  Valdis
//
//  Created by Codex on 2025-09-26.
//

import Foundation

struct ProviderDescriptor: Equatable, Sendable {
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
    var credentials: String?

    init(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String? = nil
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.keychainRef = keychainRef
        self.credentials = credentials
    }
}

extension ProviderDescriptor {
    init(provider: ProviderInstance) {
        self.init(
            kind: provider.providerKind,
            baseURL: provider.baseURL,
            keychainRef: provider.keychainRef
        )
    }

    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(provider: provider)
    }
}
