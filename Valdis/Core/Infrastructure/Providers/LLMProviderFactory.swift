//
//  LLMProviderFactory.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

enum LLMProviderFactory {
    static func make(kind: LLMProviderKind, baseURL: String, secrets: Secrets) -> LLMProvider {
        switch kind {
        case .ollama:
            let bearer = secrets[.bearer]?.stringValue
            return OllamaProvider(baseURL: baseURL, bearer: bearer)
        }
    }
}
