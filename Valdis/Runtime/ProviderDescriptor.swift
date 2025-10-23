//
//  ProviderDescriptor.swift
//  Valdis
//
//  Created by Codex on 2025-09-26.
//

import Foundation

struct ProviderDescriptor: Equatable, Sendable {
    var id: UUID
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
    var credentials: String?
    var connectionType: ConnectionType
    var endpointScope: EndpointScope?

    init(
        id: UUID,
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String? = nil,
        connectionType: ConnectionType = .http,
        endpointScope: EndpointScope? = nil
    ) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.keychainRef = keychainRef
        self.credentials = credentials
        self.connectionType = connectionType
        self.endpointScope = endpointScope
    }
}

extension ProviderDescriptor {
    init(provider: ProviderInstance) {
        self.init(
            id: provider.id,
            kind: provider.providerKind,
            baseURL: provider.baseURL,
            keychainRef: provider.keychainRef,
            credentials: nil,
            connectionType: provider.connectionType,
            endpointScope: provider.endpointScope
        )
    }

    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(provider: provider)
    }
}
