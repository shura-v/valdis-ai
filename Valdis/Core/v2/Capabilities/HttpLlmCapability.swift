import AnyLanguageModel
import Foundation

actor HttpLlmCapability {
    struct Configuration: Equatable, Sendable {
        let apiType: LlmAPIType
        let baseURL: URL
        let keychainRef: String

        init(apiType: LlmAPIType, baseURL: String, keychainRef: String = "") throws {
            guard let url = URL(string: baseURL),
                  let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  url.host?.isEmpty == false else {
                throw AppError(code: .provider(.invalidBaseURL))
            }
            self.apiType = apiType
            self.baseURL = url
            self.keychainRef = keychainRef
        }
    }

    nonisolated let configuration: Configuration

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    nonisolated func languageModel(
        modelID: String,
        apiKey: String,
        transport: any HTTPTransport
    ) throws -> any LanguageModel {
        guard modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw AppError(code: .inference(.invalidRequest))
        }
        switch configuration.apiType {
        case .completions:
            return OpenAILanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                apiVariant: .chatCompletions,
                transport: transport
            )
        case .responses:
            return OpenAILanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                apiVariant: .responses,
                transport: transport
            )
        case .anthropic:
            return AnthropicLanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                transport: transport
            )
        }
    }
}
