//
//  CredentialKind.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

/// Описывает тип секретных данных, хранящихся в Keychain.
/// Может быть безопасно расширен новыми случаями без нарушения существующего использования.
enum SecretKind: String, Codable, CaseIterable, Identifiable, Sendable {
    // API ключ для сервисов, таких как OpenAI, Anthropic и др.
    case apiKey
    // Токен Bearer для сервисов, например Ollama (необязательно).
    case bearer
    // Необязательный идентификатор организации для сервисов, похожих на OpenAI.
    case orgId
    // Заготовка для будущих секретов, таких как токены Azure AAD, клиентские секреты и др.
    case clientSecret
    
    var id: String { rawValue }
}
