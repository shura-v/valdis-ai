//
//  ProviderDescriptor.swift
//  Valdis
//
//  Created by Codex on 2025-09-26.
//

import Foundation

@available(*, deprecated, message: "Legacy provider descriptor; prefer ProviderSnapshot/ConnectionEntry.")
struct ProviderDescriptor: Equatable, Sendable {
    var id: UUID
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
    var credentials: String?
    var connectionType: ConnectionType { kind.defaultConnectionType }
    var authKind: AuthKind
    var storageKind: StorageKind { kind.defaultStorageKind }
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
        authKind: AuthKind = .none
    ) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.keychainRef = keychainRef
        self.credentials = credentials
        self.authKind = authKind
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
            authKind: provider.authKind
        )
    }

    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(provider: provider)
    }
}

extension ProviderDescriptor {
    init(snapshot: ProviderSnapshot) {
        self.init(
            id: snapshot.id,
            kind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            credentials: nil,
            authKind: snapshot.authKind
        )
    }

    /// Returns the authority model that owns canonical conversation history for this provider.
    ///
    /// - Returns: `.remote` for server-backed descriptors where the remote runtime controls
    ///   history and must echo client identifiers; `.local` for every other provider kind
    ///   where the local runtime is the source of truth.
    var conversationAuthority: ConversationAuthority {
        switch kind {
        case .serverBacked:
            return .remote
        case .ollama, .apple, .whisper:
            return .local
        }
    }
}
