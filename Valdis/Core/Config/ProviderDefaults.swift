//
//  ProviderDefaults.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//


enum ProviderDefaults {
    enum LLM {
        enum Ollama {
            static let localBaseURL: String = "http://localhost:11434"
        }

        enum ServerBacked {
            /// Общий дефолтный порт для локального или удалённого Realtime-сервера.
            static let defaultPort: Int = 11_303
            static let defaultRealtimePayloadLimitBytes: Int = 900 * 1024
        }
    }
}
