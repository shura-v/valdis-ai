//
//  AppDependencies.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData
import SwiftUI

/// Единая корзина зависимостей приложения.
/// Хранит сервисы/репозитории, чтобы их не создавать заново в каждом экране.
@MainActor
final class AppDependencies: ObservableObject {
    // Базовые штуки
    let modelContext: ModelContext

    let settings: AppSettings = AppSettings()
    // Репозитории
    let secretRepo: SecretRepositoryImpl = SecretRepositoryImpl()
    let llmRepo: LLMProviderRepository
    let sttRepo: STTRepository
    let ttsRepo: TTSRepository

    init(modelContext: ModelContext) {
        self.modelContext = modelContext

        self.llmRepo = LLMProviderRepositoryImpl(
            context: modelContext,
            secretRepo: secretRepo,
        )
        self.sttRepo = STTRepositoryImpl(context: modelContext)
        self.ttsRepo = TTSRepositoryImpl(context: modelContext)
    }

    static func resetAll(context: ModelContext) throws {
        try context.delete(model: Chat.self)
        try context.delete(model: LLMConfig.self)
        try context.delete(model: STTConfig.self)
        try context.delete(model: TTSConfig.self)
        try context.save()

        AppSettings.reset()
        try SecretRepositoryImpl().deleteAllSecrets()
    }
}
