import AnyLanguageModel
import Foundation
import HTTPTypes
import HTTPTypesFoundation

extension HttpLlmCapability {
    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        do {
            let transport = try authorizedTransport()
            let models: [LlmModel]
            switch configuration.apiType {
            case .completions, .responses:
                let url = configuration.baseURL.appending(path: "models")
                let list: OpenAIModelList = try await transport.modelPage(at: url)
                models = list.data.map { LlmModel(id: $0.id) }
            case .anthropic:
                let endpoint = configuration.baseURL.appending(path: "v1/models")
                let headers: HTTPFields = [HTTPField.Name("anthropic-version")!: AnthropicLanguageModel.defaultAPIVersion]
                var url = endpoint
                var cursors = Set<String>()
                var items: [LlmModel] = []
                while true {
                    let page: AnthropicModelPage = try await transport.modelPage(at: url, headers: headers)
                    items.append(contentsOf: page.data.map { model in
                        let image: LlmModalitySupportState = model.capabilities?.image_input.map { $0.supported ? .supported : .unsupported } ?? .unknown
                        return LlmModel(id: model.id, displayName: model.display_name, supportedInputs: .init(image: image))
                    })
                    guard page.has_more else { break }
                    guard let cursor = page.last_id, !cursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          cursors.insert(cursor).inserted else {
                        throw AppError(code: .provider(.invalidResponse), details: .init(["field": "last_id"]))
                    }
                    url = endpoint.appending(queryItems: [URLQueryItem(name: "after_id", value: cursor)])
                }
                models = items
            }
            guard models.allSatisfy({ !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw AppError(code: .provider(.invalidResponse), details: .init(["field": "id"]))
            }
            return models
        } catch is DecodingError {
            throw AppError(code: .provider(.invalidResponse), details: .init(["operation": "list_models"]))
        } catch {
            throw AppError.from(error)
        }
    }
}

private extension HttpLlmTransport {
    func modelPage<Page: Decodable & Sendable>(at url: URL, headers: HTTPFields = [:]) async throws -> Page {
        try await send(request: HTTPRequest(method: .get, url: url, headerFields: headers), body: nil, timeout: nil) { _, body in
            let data = try await body.collect()
            guard let text = String(data: data, encoding: .utf8), HttpLlmValidationJSON.hasValidSyntax(text) else {
                throw AppError(code: .provider(.invalidResponse), details: .init(["operation": "list_models"]))
            }
            return try JSONDecoder().decode(Page.self, from: data)
        }
    }
}

private struct OpenAIModelList: Decodable {
    struct Model: Decodable { let id: String }
    let data: [Model]
}

private struct AnthropicModelPage: Decodable {
    struct Model: Decodable {
        struct Capabilities: Decodable {
            struct Support: Decodable { let supported: Bool }
            let image_input: Support?
        }
        let id: String
        let display_name: String?
        let capabilities: Capabilities?
    }
    let data: [Model]
    let has_more: Bool
    let last_id: String?
}
