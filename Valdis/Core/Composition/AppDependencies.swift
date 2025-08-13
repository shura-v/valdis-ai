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
    let keychain: KeychainService
    let settingsStore: AppSettingsStore

    // Репозитории
    let llmRepo: LLMRepository
    let sttRepo: STTRepository
    let ttsRepo: TTSRepository

    init(modelContext: ModelContext) {
        self.modelContext = modelContext

        // Инициализация низкоуровневых сервисов
        self.keychain = SystemKeychainService()
        self.settingsStore = UserDefaultsAppSettingsStore()

        // Репозитории
        self.llmRepo = DefaultLLMRepository(
            context: modelContext,
            keychain: keychain,
        )
        self.sttRepo = DefaultSTTRepository(context: modelContext)
        self.ttsRepo = DefaultTTSRepository(context: modelContext)
    }

    static var preview: AppDependencies {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(
            for: _PreviewDummyModel.self,
            configurations: config
        )
        return AppDependencies(modelContext: container.mainContext)
    }
}
