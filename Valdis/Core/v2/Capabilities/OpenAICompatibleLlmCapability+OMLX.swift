import Foundation

extension OpenAICompatibleLlmCapability {
    func oMLXChatModelIDs() async throws -> Set<String> {
        let modelsURL = try modelsURL(kind: "openai-compatible")
        let statusURL = modelsURL.appendingPathComponent("status")
        var request = URLRequest(url: statusURL)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        if let token = try resolvedToken(for: "openai-compatible") {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "omlx_models_status_invalid_response"
                ])
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppError(
                code: AppError.fromStatusCode(http.statusCode).code,
                details: AppErrorDetails([
                    "provider_error": "omlx_models_status_http_error",
                    "provider_reason": httpErrorMessage(statusCode: http.statusCode, data: data),
                    "status_code": String(http.statusCode)
                ])
            )
        }

        do {
            let status = try JSONDecoder().decode(OMLXModelsStatusResponse.self, from: data)
            return Self.chatModelIDs(from: status)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "omlx_models_status_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
    }

    nonisolated static func chatModelIDs(from status: OMLXModelsStatusResponse) -> Set<String> {
        Set(
            status.models.compactMap { model in
                switch model.modelType.lowercased() {
                case "llm", "vlm":
                    return model.id
                default:
                    return nil
                }
            }
        )
    }
}

struct OMLXModelsStatusResponse: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        let id: String
        let modelType: String

        private enum CodingKeys: String, CodingKey {
            case id
            case modelType = "model_type"
        }
    }

    let models: [Model]
}
