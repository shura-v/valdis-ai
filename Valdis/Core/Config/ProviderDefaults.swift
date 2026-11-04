// q
//  ProviderDefaults.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//
import Foundation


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

        enum Ollama {
            #if os(macOS)
                static let localBaseURL: String = "http://localhost:11434"
            #else
                static let localBaseURL: String = ""
            #endif
            static let maxPromptTokens: Int = 8 * 1024
            static let maxOutputTokens: Int = 5_000
            static let responseTimeout: TimeInterval = 600
        }

        enum OpenAICompatible {
            static let openAIBaseURL: String = "https://api.openai.com/v1"
            #if os(macOS)
                static let customBaseURL: String = "http://localhost:8000/v1"
            #else
                static let customBaseURL: String = ""
            #endif

            static let openRouterBaseURL: String = "https://openrouter.ai/api/v1"
            static let deepSeekBaseURL: String = "https://api.deepseek.com"
            static let grokBaseURL: String = "https://api.x.ai/v1"
            static let lmStudioBaseURL: String = "http://localhost:1234/v1"
            static let maxPromptTokens: Int = Ollama.maxPromptTokens
            static let maxOutputTokens: Int = 5_000
            static let defaultResponseTimeout: TimeInterval = LLM.defaultResponseTimeout
            static let localResponseTimeout: TimeInterval = 600

            static func baseURL(for kind: String) -> String {
                switch kind.lowercased() {
                case "openai-compatible":
                    return customBaseURL
                case "openrouter":
                    return openRouterBaseURL
                case "deepseek":
                    return deepSeekBaseURL
                case "grok":
                    return grokBaseURL
                case "lmstudio":
                    return lmStudioBaseURL
                default:
                    return openAIBaseURL
                }
            }

            static func isLocalKind(_ kind: String) -> Bool {
                switch kind.lowercased() {
                case "lmstudio", "openai-compatible":
                    return true
                default:
                    return false
                }
            }

            static func responseTimeout(for kind: String) -> TimeInterval {
                isLocalKind(kind) ? localResponseTimeout : defaultResponseTimeout
            }
        }

        enum Anthropic {
            static let baseURL: String = "https://api.anthropic.com"
            static let maxPromptTokens: Int = safeMinimumPromptTokens
            static let defaultModel: String = "claude-3-5-sonnet-latest"
            static let models: [String] = [
                "claude-3-5-sonnet-latest",
                "claude-3-5-haiku-latest",
                "claude-3-7-sonnet-latest"
            ]
            static let maxOutputTokens: Int = 5_000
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
        static let defaultResponseTimeout: TimeInterval = 60

        static func responseTimeout(
            providerKind: ProviderKind,
            openAICompatibleKind: String? = nil
        ) -> TimeInterval {
            switch providerKind {
            case .ollama:
                return Ollama.responseTimeout
            case .openAICompatible:
                return OpenAICompatible.responseTimeout(for: openAICompatibleKind ?? "openai")
            default:
                return defaultResponseTimeout
            }
        }
    }
}
