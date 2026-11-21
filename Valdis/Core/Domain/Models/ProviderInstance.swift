import Foundation

typealias ProviderInstance = AppSchemaV6.ProviderInstance

extension ProviderInstance {
    var capability: Capability { Capability(rawValue: capabilityRaw) ?? .llm }
    var providerKind: ProviderKind? { ProviderKind(rawValue: providerKindRaw) }
    var authKind: AuthKind {
        get { AuthKind(rawValue: authKindRaw) ?? .none }
        set { authKindRaw = newValue.rawValue }
    }

    func touch() { updatedAt = .now }

    static func make(
        capability: Capability,
        providerKind: ProviderKind,
        authKind: AuthKind? = nil,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = ""
    ) -> ProviderInstance {
        let row = ProviderInstance()
        row.id = UUID()
        row.capabilityRaw = capability.rawValue
        row.providerKindRaw = providerKind.rawValue
        row.authKind = authKind ?? .none
        row.label = label
        row.baseURL = baseURL
        row.keychainRef = keychainRef
        if providerKind != .http { row.assignKeychainRefIfNeeded() }
        row.createdAt = .now
        row.touch()
        return row
    }

    func assignKeychainRefIfNeeded() {
        if keychainRef.isEmpty {
            keychainRef = "kc.\(providerKindRaw).\(UUID().uuidString)"
            touch()
        }
    }

    func toSnapshot() -> ProviderSnapshot? {
        guard let providerKind else { return nil }
        return ProviderSnapshot(
            id: id,
            capability: capability,
            kind: providerKind,
            label: providerKind == .http ? label : (label.nonEmpty ?? providerKind.label),
            baseURL: baseURL,
            authKind: authKind,
            keychainRef: keychainRef,
            updatedAt: updatedAt,
            apiType: LlmAPIType(rawValue: apiTypeRaw)
        )
    }
}

struct ProviderSnapshot: Identifiable, Equatable, Sendable {
    var id: UUID
    var capability: Capability
    var kind: ProviderKind
    var label: String
    var baseURL: String
    var authKind: AuthKind = .none
    var keychainRef: String = ""
    var credentials: String? = nil
    var updatedAt: Date = .init()
    var apiType: LlmAPIType? = nil

    var displayName: String { kind == .http ? (label.nonEmpty ?? baseURL) : label }
    var providerKind: ProviderKind { kind }
    var connectionType: ConnectionType { kind.defaultConnectionType }
    var storageKind: StorageKind { kind.defaultStorageKind }
    var conversationAuthority: ConversationAuthority { kind == .serverBacked ? .remote : .local }
    var requiresConnection: Bool { connectionType != .onDevice }
    var requiresPersistentConnection: Bool { kind == .serverBacked }

    var subtitle: String {
        switch kind {
        case .http, .serverBacked:
            return baseURL.nonEmpty ?? "No endpoint configured"
        default:
            return kind.rawValue.capitalized
        }
    }

    var hasConfiguredEndpoint: Bool {
        switch connectionType {
        case .onDevice:
            return true
        case .http, .serverBacked:
            return baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    var authCredentials: AuthCredentials {
        switch authKind {
        case .none:
            return .none
        case .bearer:
            if let credentials, credentials.isEmpty == false {
                return .bearerInline(token: credentials)
            }
            guard keychainRef.isEmpty == false else { return .none }
            return .bearerKeychain(ref: keychainRef)
        }
    }

    var realtimeURL: URL? {
        guard connectionType == .serverBacked else { return nil }
        guard let endpoint = ServerBackedEndpoint(rawValue: baseURL) else { return nil }
        return endpoint.appendingRealtimePath("api/v1/realtime")
    }
}
