import Foundation
import SwiftData

/// Контракт репозитория LLM.
/// Работает по принципу: одна конфигурация на каждый LLMKind.
@MainActor
protocol LLMRepository: SecretAwareRepository {
    func getOrCreate(kind: LLMKind) throws -> LLMConfig
    func current(kind: LLMKind) throws -> LLMConfig?
    @discardableResult func update(
        kind: LLMKind,
        modelName: String?,
        baseURL: String?,
        secret: Secret?
    ) throws -> LLMConfig
    func availableModels(kind: LLMKind) async throws -> [String]
}

/// Реализация репозитория LLM с поддержкой хранения секретов в Keychain.
@MainActor
final class DefaultLLMRepository: LLMRepository {
    private let context: ModelContext
    let keychain: KeychainService

    init(context: ModelContext, keychain: KeychainService) {
        self.context = context
        self.keychain = keychain
    }

    func getOrCreate(kind: LLMKind) throws -> LLMConfig {
        var descriptor = FetchDescriptor<LLMConfig>(
            predicate: #Predicate { $0.kindRaw == kind.rawValue },
        )
        descriptor.fetchLimit = 1
        if let cfg = try context.fetch(descriptor).first {
            return cfg
        }
        let cfg = LLMConfig(kind: kind, modelName: "")
        context.insert(cfg)
        try context.save()
        return cfg
    }

    func current(kind: LLMKind) throws -> LLMConfig? {
        var descriptor = FetchDescriptor<LLMConfig>(
            predicate: #Predicate { $0.kindRaw == kind.rawValue }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    @discardableResult
    func update(
        kind: LLMKind,
        modelName: String?,
        baseURL: String?,
        secret: Secret?
    ) throws -> LLMConfig {
        let cfg = try getOrCreate(kind: kind)
        if let modelName { cfg.modelName = modelName }
        if let baseURL { cfg.baseURL = baseURL }
        cfg.updatedAt = .now
        if let secret {
            try setSecret(secret: secret, for: cfg.id, synchronizable: true)
        }
        try context.save()
        return cfg
    }

    func availableModels(kind: LLMKind) async throws -> [String] {
        guard let cfg = try current(kind: kind) else {
            return []
        }

        switch kind {
        case .ollama:
            let baseURL =
                (cfg.baseURL.isEmpty
                ? DefaultOllamaClient.defaultURL : cfg.baseURL).normalizedURL()
            let bearerSecret = try getSecret(for: cfg.id, kind: .bearer)
            let bearer = bearerSecret?.isEmpty == false ? bearerSecret : nil
            let client = DefaultOllamaClient(baseURL: baseURL, bearer: bearer)
            return try await client.listModels()
        }
    }
}
