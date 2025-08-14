import Foundation
import SwiftData

/// Контракт репозитория LLM.
/// Работает по принципу: одна конфигурация на каждый LLMKind.


/// Реализация репозитория LLM с поддержкой хранения секретов в Keychain.
@MainActor
final class LLMProviderRepositoryImpl: LLMProviderRepository {
    private let context: ModelContext
    private let secretRepo: SecretRepository

    init(context: ModelContext, secretRepo: SecretRepository) {
        self.context = context
        self.secretRepo = secretRepo
    }

    func getOrCreate(kind: LLMProviderKind) throws -> LLMConfig {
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

    func current(kind: LLMProviderKind) throws -> LLMConfig? {
        var descriptor = FetchDescriptor<LLMConfig>(
            predicate: #Predicate { $0.kindRaw == kind.rawValue }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    @discardableResult
    func update(
        kind: LLMProviderKind,
        modelName: String?,
        baseURL: String?,
        secrets: Secrets
    ) throws -> LLMConfig {
        let cfg = try getOrCreate(kind: kind)
        if let modelName { cfg.modelName = modelName }
        if let baseURL { cfg.baseURL = baseURL }
        cfg.updatedAt = .now
        for (_, secret) in secrets {
            try self.secretRepo.setSecret(secret, for: cfg.id, synchronizable: true)
        }
        try context.save()
        return cfg
    }

    func availableModels(kind: LLMProviderKind) async throws -> [String] {
        guard let cfg = try current(kind: kind) else {
            return []
        }

        switch kind {
        case .ollama:
            let baseURL =
                (cfg.baseURL.isEmpty
                ? OllamaProvider.defaultURL : cfg.baseURL).normalizedURL()
            let bearerSecret = try self.secretRepo.getSecret(kind: .bearer, for: cfg.id)
            let bearer = bearerSecret?.stringValue?.isEmpty == false ? bearerSecret?.stringValue : nil
            let client = OllamaProvider(baseURL: baseURL, bearer: bearer)
            return try await client.listModels()
        }
    }
}
