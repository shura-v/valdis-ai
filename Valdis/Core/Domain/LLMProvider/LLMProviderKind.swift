//
//  LLMProviderKind.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//


enum LLMProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case ollama
    
    var id: String { rawValue }
    
    /// Флаг, указывающий, требуется ли для данного LLM базовый URL.
    /// Используется для определения необходимости настройки адреса сервера при работе с конкретным LLM.
    var requiresBaseURL: Bool {
        switch self {
        case .ollama:
            return true
        }
    }
}
