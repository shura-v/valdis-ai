//
//  AppProfileRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation
import SwiftData



@MainActor
final class AppProfileRepositoryImpl: AppProfileRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }
    func get() throws -> AppProfile {
        var descriptor = FetchDescriptor<AppProfile>(
            predicate: #Predicate { $0.singletonKey == "singleton" },
        )
        descriptor.fetchLimit = 1
        if let profile = try context.fetch(descriptor).first { return profile }
        let profile = AppProfile()
        context.insert(profile)
        try context.save()
        return profile
    }

    func currentLLMKind() throws -> LLMProviderKind { try get().currentLLMKind }
    func currentSTTKind() throws -> STTKind { try get().currentSTTKind }
    func currentTTSKind() throws -> TTSKind { try get().currentTTSKind }

    // MARK: write
    @discardableResult
    func setCurrentLLMKind(_ kind: LLMProviderKind) throws -> AppProfile {
        let p = try get()
        guard p.currentLLMKind != kind else { return p }
        p.currentLLMKind = kind
        p.updatedAt = .now
        try context.save()
        return p
    }

    @discardableResult
    func setCurrentSTTKind(_ kind: STTKind) throws -> AppProfile {
        let p = try get()
        guard p.currentSTTKind != kind else { return p }
        p.currentSTTKind = kind
        p.updatedAt = .now
        try context.save()
        return p
    }

    @discardableResult
    func setCurrentTTSKind(_ kind: TTSKind) throws -> AppProfile {
        let p = try get()
        guard p.currentTTSKind != kind else { return p }
        p.currentTTSKind = kind
        p.updatedAt = .now
        try context.save()
        return p
    }
}
