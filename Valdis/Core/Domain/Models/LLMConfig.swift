//
//  ProviderConfig.swift
//  Valdis
//
//  Определяет модель SwiftData, описывающую запись провайдера (LLM/TTS бэкенд).
//  ВАЖНО: Секреты (API ключи, токены доступа) НЕ хранятся в SwiftData.
//  Они хранятся в Keychain под детерминированными именами, сформированными из UUID провайдера
//  и типа учетных данных, например:
//    "valdis::<providerUUID>::<credentialKind>"
//  Эта модель содержит только неперсистентные метаданные и предоставляет информацию о необходимых
//  слотах для секретов через вычисляемое свойство, которое не сохраняется.
//
//  Создано Александром Власовым 12.08.2025.
//

import SwiftData
import Foundation

/// `ProviderKind` — это enum, объявленный в другом месте (например, .ollama, .openAI, .localAI).
/// `CredentialKind` — enum для типов секретных данных (например, .apiKey, .bearer, .orgId).

@Model
final class LLMConfig {
    @Attribute(.unique) var id: UUID
    var kind: LLMKind
    var modelName: String

    // Сетевой эндпоинт, если применимо (например, "http://127.0.0.1:11434" для Ollama).
    // Опционально, так как некоторым провайдерам это может не понадобиться.
    var baseURL: String?
    
    var createdAt: Date
    var updatedAt: Date
    
    init(
        id: UUID = UUID(),
        kind: LLMKind,
        modelName: String,
        baseURL: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.modelName = modelName
        self.baseURL = baseURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
    
    // MARK: - Вычисляемая/временная информация
    

    /// **Неперсистентный** список типов секретов, которые имеет смысл запрашивать для данного провайдера.
    /// Этот список может содержать как обязательные, так и опциональные учетные данные.
    /// Например, для некоторых провайдеров (например, Ollama) bearer токен не обязателен — поле может быть показано в UI, но разрешено оставлять его пустым.
    /// UI может по этому списку отрисовать нужные поля, а репозиторий — валидировать наличие секретов, если они действительно требуются.
    @Transient
    var requiredCredentialKinds: [SecretKind] {
        switch kind {
        case .ollama:
            // Ollama может работать локально без авторизации → bearer токен необязателен;
            // UI может показывать поле, но разрешать оставлять его пустым.
            return [.bearer]
        }
    }
}
