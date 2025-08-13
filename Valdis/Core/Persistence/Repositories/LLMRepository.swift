import SwiftData
import Foundation


/// Контракт репозитория LLM.
/// Работает по принципу: одна конфигурация на каждый LLMKind.
@MainActor
protocol LLMRepository {
    func getOrCreate(kind: LLMKind) throws -> LLMConfig

    @discardableResult
    func update(
        kind: LLMKind,
        modelName: String?,
        baseURL: String?,
        secret: Secret?
    ) throws -> LLMConfig
}

/// Реализация репозитория LLM с поддержкой хранения секретов в Keychain.
@MainActor
final class DefaultLLMRepository: LLMRepository, SecretAwareRepository {
    private let context: ModelContext
    let keychain: KeychainService

    init(context: ModelContext, keychain: KeychainService) {
        self.context = context
        self.keychain = keychain
    }

    func getOrCreate(kind: LLMKind) throws -> LLMConfig {
        let descriptor = FetchDescriptor<LLMConfig>(predicate: #Predicate { $0.kind == kind })
        let found = try context.fetch(descriptor)
        if let first = found.first {
            return first
        }
        let cfg = LLMConfig(
            kind: kind,
            modelName: "",
        )
        context.insert(cfg)
        try context.save()
        return cfg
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
}
