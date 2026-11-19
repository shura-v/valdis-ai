//
//  ProviderInstance.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//
import SwiftData
import Foundation

/// ProviderInstance — конкретное подключение провайдера под роль (LLM/STT/TTS).
/// Зачем нужна:
/// - описывает «куда» и «каким способом» подключаемся (local/remote/cloud)
/// - хранит метаданные для UI (label) и ссылку на секрет (`keychainRef`)
/// - служит якорем для LastResource/RoleSelection
/// Поля:
/// - capabilityRaw / providerKindRaw — доменные типы в raw-строках
/// - baseURL — адрес для remote/cloud (пусто для local)
/// - keychainRef — ключ в Keychain, сам секрет в БД не храним
/// - isDeviceBound — true для чисто локальных инстансов (не синкаем)
/// Поведение:
/// - touch() обновляет updatedAt; зови перед сохранением/после правок
/// - make(...) — удобная фабрика для корректного создания объекта с таймстемпами
@Model
final class ProviderInstance {
    var id: UUID = IdGenerator.null
    var capabilityRaw: String = Capability.llm.rawValue
    var providerKindRaw: String = ProviderKind.ollama.rawValue
    var authKindRaw: String = AuthKind.none.rawValue
    var label: String = ""
    var baseURL: String = ""          // "" = нет
    var keychainRef: String = ""      // "" = нет
    var createdAt: Date = Date.init()
    var updatedAt: Date = Date.init()
    var paramsData: Data? = nil
    var metadataJSON: Data = Data()

    // helpers
    var capability: Capability { get { .init(rawValue: capabilityRaw) ?? .llm } set { capabilityRaw = newValue.rawValue } }
    var providerKind: ProviderKind { get { .init(rawValue: providerKindRaw) ?? .ollama } set { providerKindRaw = newValue.rawValue } }
    var storageKind: StorageKind { providerKind.defaultStorageKind }

    var connectionType: ConnectionType { providerKind.defaultConnectionType }

    var authKind: AuthKind {
        get { AuthKind(rawValue: authKindRaw) ?? .none }
        set { authKindRaw = newValue.rawValue }
    }

    func touch() {
        updatedAt = .init()
    }

    var params: ProviderInstanceParams {
        get {
            guard let paramsData else { return .default }
            do {
                return try JSONDecoder().decode(ProviderInstanceParams.self, from: paramsData)
            } catch {
                return .default
            }
        }
        set {
            paramsData = try? JSONEncoder().encode(newValue)
            touch()
        }
    }

    init() {}

    static func make(
        capability: Capability,
        providerKind: ProviderKind,
        authKind: AuthKind? = nil,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        isDeviceBound: Bool = false,
        params: ProviderInstanceParams = .default
    ) -> ProviderInstance {
        let x = ProviderInstance()
        x.id = UUID()
        x.capability = capability
        x.providerKind = providerKind
        x.authKind = authKind ?? .none
        x.label = label
        x.baseURL = baseURL
        x.keychainRef = keychainRef.isEmpty ? Self.generateKeychainRef(for: providerKind) : keychainRef
        x.params = params
        x.createdAt = .now
        x.touch()
        return x
    }

    /// Генератор стабильной ссылки на секрет в Keychain
    private static func generateKeychainRef(for kind: ProviderKind) -> String {
        "kc.\(kind.rawValue).\(UUID().uuidString)"
    }

    /// Если keychainRef пуст — назначает новый стабильный ref. Вызывать до сохранения.
    func assignKeychainRefIfNeeded() {
        if self.keychainRef.isEmpty {
            self.keychainRef = Self.generateKeychainRef(for: self.providerKind)
            self.touch()
        }
    }

    func toSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(
            id: id,
            capability: capability,
            kind: providerKind,
            label: label.nonEmpty ?? providerKind.label,
            baseURL: baseURL,
            authKind: authKind,
            keychainRef: keychainRef,
            credentials: nil,
            updatedAt: updatedAt,
            params: params
        )
    }
}


struct ProviderSnapshot: Identifiable, Equatable, Sendable {
    var id: UUID
    var capability: Capability
    var kind: ProviderKind
    var label: String
    var baseURL: String
    var authKind: AuthKind
    var keychainRef: String
    var credentials: String?
    var updatedAt: Date
    var params: ProviderInstanceParams

    var displayName: String { label }

    var connectionType: ConnectionType { kind.defaultConnectionType }
    var storageKind: StorageKind { kind.defaultStorageKind }
    var conversationAuthority: ConversationAuthority {
        switch kind {
        case .serverBacked:
            return .remote
        case .http, .ollama, .openAICompatible, .anthropic, .apple, .whisper, .ttsKit:
            return .local
        }
    }

    var requiresConnection: Bool { connectionType != .onDevice }
    var requiresPersistentConnection: Bool { kind == .serverBacked }
    var failsPreflightOnCredentialReadError: Bool {
        switch kind {
        case .openAICompatible:
            return ProviderDefaults.LLM.OpenAICompatible.isLocalKind(
                params.openAICompatibleKind ?? ""
            ) == false
        case .anthropic:
            return true
        case .http, .ollama, .serverBacked, .apple, .whisper, .ttsKit:
            return false
        }
    }

    var providerKind: ProviderKind { kind }

    var subtitle: String {
        switch kind {
        case .http, .ollama, .openAICompatible, .serverBacked:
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

    var isVisibleInCapabilitySetup: Bool {
        #if os(iOS)
            guard capability == .llm else { return true }
            switch kind {
            case .anthropic:
                return false
            case .openAICompatible:
                return params.openAICompatibleKind?.lowercased() == "lmstudio"
            case .http, .serverBacked, .ollama, .apple, .whisper, .ttsKit:
                return true
            }
        #else
            return true
        #endif
    }

    init(
        id: UUID,
        capability: Capability,
        kind: ProviderKind,
        label: String,
        baseURL: String,
        authKind: AuthKind = .none,
        keychainRef: String = "",
        credentials: String? = nil,
        updatedAt: Date = .init(),
        params: ProviderInstanceParams = .default
    ) {
        self.id = id
        self.capability = capability
        self.kind = kind
        self.label = label
        self.baseURL = baseURL
        self.authKind = authKind
        self.keychainRef = keychainRef
        self.credentials = credentials
        self.updatedAt = updatedAt
        self.params = params
    }
}

extension ProviderSnapshot {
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

struct ProviderInstanceParams: Codable, Equatable, Sendable {
    /// Marker for OpenAI-compatible providers (e.g., "openai", "openrouter", "deepseek").
    var openAICompatibleKind: String?

    static let `default` = ProviderInstanceParams()
}
