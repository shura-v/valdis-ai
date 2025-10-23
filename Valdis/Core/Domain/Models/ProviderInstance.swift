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
/// - capabilityRaw / providerKindRaw / storageKindRaw — доменные типы в raw-строках
/// - baseURL — адрес для remote/cloud (пусто для local)
/// - keychainRef — ключ в Keychain, сам секрет в БД не храним
/// - isDeviceBound — true для чисто локальных инстансов (не синкаем)
/// - connectionTypeRaw — тип транспорта (on-device/http/server-backed)
/// - endpointScopeRaw — область действия эндпоинта (in-app/on-device/remote/unknown)
/// Поведение:
/// - touch() обновляет updatedAt; зови перед сохранением/после правок
/// - make(...) — удобная фабрика для корректного создания объекта с таймстемпами
@Model
final class ProviderInstance {
    var id: UUID = UUID.null
    var capabilityRaw: String = Capability.llm.rawValue
    var providerKindRaw: String = ProviderKind.ollama.rawValue
    var storageKindRaw: String = StorageKind.remote.rawValue
    var connectionTypeRaw: String = ConnectionType.http.rawValue
    var endpointScopeRaw: String = EndpointScope.unknown.rawValue
    var authKindRaw: String = AuthKind.none.rawValue
    var label: String = ""
    var baseURL: String = ""          // "" = нет
    var keychainRef: String = ""      // "" = нет
    var createdAt: Date = Date.init()
    var updatedAt: Date = Date.init()

    // helpers
    var capability: Capability { get { .init(rawValue: capabilityRaw) ?? .llm } set { capabilityRaw = newValue.rawValue } }
    var providerKind: ProviderKind { get { .init(rawValue: providerKindRaw) ?? .ollama } set { providerKindRaw = newValue.rawValue } }
    var storageKind: StorageKind {
        get { .init(rawValue: storageKindRaw) ?? .remote }
        set { storageKindRaw = newValue.rawValue }
    }

    var connectionType: ConnectionType {
        get { .init(rawValue: connectionTypeRaw) ?? .http }
        set { connectionTypeRaw = newValue.rawValue }
    }

    var endpointScope: EndpointScope {
        get { .init(rawValue: endpointScopeRaw) ?? .unknown }
        set { endpointScopeRaw = newValue.rawValue }
    }

    var authKind: AuthKind {
        get {
            let stored = AuthKind(rawValue: authKindRaw) ?? .none
            if stored == .none, keychainRef.isEmpty == false {
                return .bearer
            }
            return stored
        }
        set { authKindRaw = newValue.rawValue }
    }

    func touch() {
        updatedAt = .init()
    }

    init() {}
    
    static func make(
        capability: Capability,
        providerKind: ProviderKind,
        storageKind: StorageKind,
        connectionType: ConnectionType = .http,
        endpointScope: EndpointScope = .unknown,
        authKind: AuthKind? = nil,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        isDeviceBound: Bool = false
    ) -> ProviderInstance {
        let x = ProviderInstance()
        x.id = UUID()
        x.capability = capability
        x.providerKind = providerKind
        x.storageKind = storageKind
        x.connectionType = connectionType
        x.endpointScope = endpointScope
        x.authKind = authKind ?? .none
        x.label = label
        x.baseURL = baseURL
        x.keychainRef = keychainRef.isEmpty ? Self.generateKeychainRef(for: providerKind) : keychainRef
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
            connectionType: connectionType,
            endpointScope: endpointScope
        )
    }
}


struct ProviderSnapshot: Identifiable, Equatable, Sendable {
    var id: UUID
    var capability: Capability
    var kind: ProviderKind
    var label: String
    var baseURL: String
    var connectionType: ConnectionType
    var endpointScope: EndpointScope

    var displayName: String { label }

    var subtitle: String {
        switch kind {
        case .ollama, .serverBacked:
            return baseURL.nonEmpty ?? "No endpoint configured"
        default:
            return kind.rawValue.capitalized
        }
    }
}
