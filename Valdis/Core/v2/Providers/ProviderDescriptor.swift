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
    var storageKind: StorageKind
    var connectionType: ConnectionType
    var endpointScope: EndpointScope?
    var authKind: AuthKind
    var authCredentials: AuthCredentials {
        if let credentials, credentials.isEmpty == false {
            return .bearerInline(token: credentials)
        }
        if keychainRef.isEmpty == false {
            return .bearerKeychain(ref: keychainRef)
        }
        return .none
    }

    init(
        id: UUID,
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String? = nil,
        storageKind: StorageKind = .remote,
        connectionType: ConnectionType? = nil,
        endpointScope: EndpointScope? = nil,
        authKind: AuthKind = .none
    ) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.keychainRef = keychainRef
        self.credentials = credentials
        self.storageKind = storageKind
        self.connectionType = connectionType ?? kind.defaultConnectionType
        self.endpointScope = endpointScope
        self.authKind = authKind
    }
}

private extension ProviderKind {
    var defaultConnectionType: ConnectionType {
        switch self {
        case .serverBacked:
            return .serverBacked
        case .ollama:
            return .http
        case .apple, .whisper:
            return .onDevice
        }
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
            storageKind: provider.storageKind,
            connectionType: provider.connectionType,
            endpointScope: provider.endpointScope,
            authKind: provider.authKind
        )
    }

    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(provider: provider)
    }
}

extension ProviderDescriptor {
    /// Returns the authority model that owns canonical conversation history for this provider.
    ///
    /// - Returns: `.server` for server-backed descriptors where the remote runtime controls
    ///   history and must echo client identifiers; `.client` for every other provider kind
    ///   where the local client is the source of truth.
    var conversationAuthority: ConversationAuthority {
        switch connectionType {
        case .serverBacked:
            return .server
        case .onDevice, .http:
            return .client
        }
    }
}
