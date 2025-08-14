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
    let settingsStore: AppSettingsStore

    // Репозитории
    let appProfileRepo: AppProfileRepository
    let secretRepo: SecretRepositoryImpl
    let llmRepo: LLMProviderRepository
    let sttRepo: STTRepository
    let ttsRepo: TTSRepository
    
    let currentSelection: CurrentSelectionServicing
    
    init(modelContext: ModelContext) {
        self.modelContext = modelContext

        // Инициализация низкоуровневых сервисов
        self.settingsStore = AppSettingsStoreImpl()
        self.secretRepo = SecretRepositoryImpl()

        // Репозитории
        self.appProfileRepo = AppProfileRepositoryImpl(context: modelContext)
        self.llmRepo = LLMProviderRepositoryImpl(
            context: modelContext,
            secretRepo: secretRepo,
        )
        self.sttRepo = STTRepositoryImpl(context: modelContext)
        self.ttsRepo = TTSRepositoryImpl(context: modelContext)
        
        self.currentSelection = CurrentSelectionService(
            profileRepo: appProfileRepo,
            llmRepo: llmRepo,
            sttRepo: sttRepo,
            ttsRepo: ttsRepo
        )
       
    }
}
