//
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
            static let maxPromptTokens: Int = 3_250
            static let maxOutputTokens: Int = 500
            #if os(macOS)
                static let unavailableErrorMessage: String =
                    "Apple Intelligence is taking a nap — turn it on in System Settings and try again"
            #else
                static let unavailableErrorMessage: String =
                    "Apple Intelligence is taking a nap — turn it on in Settings and try again"
            #endif
        }

        enum ServerBacked {
            /// Общий дефолтный порт для локального или удалённого Realtime-сервера.
            static let defaultPort: Int = 11_303
            static let maxPayloadSizeBytes: Int = AppEnvironment.shared.clientNetworkPayloadLimitBytes
            static let minPayloadSizeBytes: Int = 100 * 1024
            /// WebSocket frame ceiling used by the Vapor server.
            static let websocketMaxFrameSizeBytes: Int = AppEnvironment.shared.serverNetworkPayloadLimitBytes
        }

        /// Conservative prompt token cap to use across providers (driven by Apple limits).
        static let safeMinimumPromptTokens: Int = Apple.maxPromptTokens
    }
}
