// q    
//  ProviderDefaults.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//


enum ProviderDefaults {
    enum LLM {
        enum Apple {
            static let defaultModelID: String = "apple.default"
            static let defaultModelDisplayName: String = "Default"
            static let defaultContextWindowTokens: Int = Int(4096 * 0.85)
        }

        enum Ollama {
            static let localBaseURL: String = "http://localhost:11434"
            static let defaultContextWindowTokens: Int = 8 * 1024
        }

        enum ServerBacked {
            /// Общий дефолтный порт для локального или удалённого Realtime-сервера.
            static let defaultPort: Int = 11_303
            static let maxPayloadSizeBytes: Int = 900 * 1024
            static let minPayloadSizeBytes: Int = 100 * 1024
            /// WebSocket frame ceiling used by the Vapor server.
            static let websocketMaxFrameSizeBytes: Int = 950 * 1024
        }

        /// Conservative context window cap to use across providers (driven by Apple limits).
        static let safeMinimumContextWindowTokens: Int = Apple.defaultContextWindowTokens
    }
}
