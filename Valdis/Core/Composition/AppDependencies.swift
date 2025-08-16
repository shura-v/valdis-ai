//
//  AppDependencies.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData

/// Единая корзина зависимостей приложения.
/// Хранит сервисы/репозитории и фабрики фасадов.
@MainActor
final class AppDependencies: ObservableObject {
    // MARK: Core
    let modelContext: ModelContext
    let settings: AppSettingsType

    init(modelContext: ModelContext, appSettings: AppSettingsType) {
        self.modelContext = modelContext
        self.settings = appSettings
    }

    // MARK: - Repositories (lazy — создаются при первом обращении)
    lazy var providerInstances = ProviderInstanceRepo(ctx: modelContext)
    lazy var roleSelection    = RoleSelectionRepo(ctx: modelContext)
    lazy var lastInstance     = LastInstanceRepo(ctx: modelContext)
    lazy var lastResource     = LastResourceRepo(ctx: modelContext)
    lazy var installables     = InstallableResourceRepo(ctx: modelContext)

    // MARK: - LLM Facade
    func makeLLMFacade(for instance: ProviderInstance) -> LLMFacadeType {
        LLMFacade(kind: instance.providerKind, baseURL: instance.baseURL, keychainRef: instance.keychainRef)
    }

    func makeLLMFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "",  credentials: String = "") -> LLMFacadeType {
        LLMFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef, credentials: credentials)
    }

    // MARK: - STT Facade
    func makeSTTFacade(for instance: ProviderInstance) -> STTFacadeType {
        STTFacade(kind: instance.providerKind, baseURL: instance.baseURL, keychainRef: instance.keychainRef)
    }

    func makeSTTFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "", credentials: String = "") -> STTFacadeType {
        STTFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef, credentials: credentials)
    }

    // MARK: - Services
    func makeSelectionService() -> SelectionService {
        SelectionService(ctx: modelContext)
    }
}
