//
//  LLMEngineFactory.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

enum LLMEngineFactory {
    static func make(kind: LLMKind, baseURL: String, secrets: Secrets) -> LLMEngine {
        switch kind {
        case .ollama:
            let bearer = secrets[.bearer]?.stringValue
            return OllamaLLMEngine(baseURL: baseURL, bearer: bearer)
        }
    }
}
