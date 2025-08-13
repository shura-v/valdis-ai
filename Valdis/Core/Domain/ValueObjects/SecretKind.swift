//
//  CredentialKind.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

/// Описывает тип секретных данных, хранящихся в Keychain.
/// Может быть безопасно расширен новыми случаями без нарушения существующего использования.
enum SecretKind: String, Codable, CaseIterable, Identifiable, Sendable {
    // Токен Bearer для сервисов, например Ollama (необязательно).
    case bearer
    
    var id: String { rawValue }
}
