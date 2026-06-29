import Foundation
import Logging
import OpenAI

extension OpenAICompatibleLlmCapability {
    func middlewares(for kind: String) -> [OpenAIMiddleware] {
        var result: [OpenAIMiddleware] = [
            OpenAICompatibleResponseMiddleware(provider: kind, logger: logger)
        ]
        if kind == "lmstudio" {
            result.append(OpenAICompatibleLMStudioMiddleware(logger: logger))
        }
        return result
    }

    func supportByModelForProvider(
        kind: String,
        relaxedModels: [OpenAIModel]?
    ) -> [String: LlmModelSupportSnapshot] {
        guard kind == "openrouter", let relaxedModels else {
            return [:]
        }
        var supportByModel: [String: LlmModelSupportSnapshot] = [:]
        supportByModel.reserveCapacity(relaxedModels.count)
        for model in relaxedModels {
            guard let id = model.id ?? model.model else { continue }
            let modalities = model.architecture?.inputModalities ?? []
            logger.debug(
                "openrouter model input modalities",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelId": .string(id),
                    "inputModalities": .string(modalities.joined(separator: ","))
                ])
            )
            supportByModel[id] = openRouterModelSupportSnapshot(for: model)
        }
        return supportByModel
    }

    func openRouterModelSupportSnapshot(for model: OpenAIModel) -> LlmModelSupportSnapshot {
        let modelID = model.id ?? model.model ?? "unknown"
        guard let modalities = model.architecture?.inputModalities else {
            logger.warning(
                "openrouter model has no input_modalities",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelId": .string(modelID)
                ])
            )
            return .unknown
        }
        let normalized = Set(modalities.map { $0.lowercased() })
        if normalized.isEmpty {
            logger.warning(
                "openrouter model input_modalities empty",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelId": .string(modelID)
                ])
            )
        }
        let text: LlmModalitySupportState = normalized.contains("text") ? .supported : .unsupported
        let hasImage = normalized.contains("image") || normalized.contains("vision")
        let image: LlmModalitySupportState = hasImage ? .supported : .unsupported
        return LlmModelSupportSnapshot(text: text, image: image, tools: .unknown)
    }

    func modelSupportSnapshot(for model: OpenAIModel) -> LlmModelSupportSnapshot {
        openRouterModelSupportSnapshot(for: model)
    }
}

struct OpenAICompatibleResponseMiddleware: OpenAIMiddleware {
    let provider: String
    let logger: Logger

    init(provider: String = "OpenRouter", logger: Logger) {
        self.provider = provider
        self.logger = logger
    }

    func intercept(response: URLResponse?, request: URLRequest, data: Data?) -> (response: URLResponse?, data: Data?) {
        guard
            let data,
            let url = request.url,
            url.path.hasSuffix("/chat/completions")
        else { return (response, data) }

        do {
            guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                logger.debug(
                    "openai_compatible_response_non_json",
                    metadata: responseMetadata(url: url, response: response, data: data)
                )
                return (response, data)
            }

            let statusCode = (response as? HTTPURLResponse)?.statusCode
            if
                let errorPayload = json["error"] as? [String: Any],
                let message = (errorPayload["message"] as? String)?.nonEmpty
            {
                let patched = try makeErrorChatResult(
                    original: json,
                    message: message,
                    statusCode: statusCode,
                    errorPayload: errorPayload
                )
                logger.error(
                    "openai_compatible_response_error",
                    metadata: responseMetadata(
                        url: url,
                        response: response,
                        data: data,
                        extra: [
                            "status": .stringConvertible(statusCode ?? 0),
                            "errorMessage": .string(message)
                        ]
                    )
                )
                return (response, patched)
            }

            if json["created"] == nil {
                json["created"] = Int(Date().timeIntervalSince1970)
                let patched = try JSONSerialization.data(withJSONObject: json)
                logger.debug(
                    "openai_compatible_response_patched_created",
                    metadata: responseMetadata(
                        url: url,
                        response: response,
                        data: patched,
                        extra: ["patchedFields": .string("created")]
                    )
                )
                return (response, patched)
            }

            return (response, data)
        } catch {
            logger.error(
                "openai_compatible_response_patch_failed",
                metadata: responseMetadata(
                    url: request.url ?? URL(fileURLWithPath: "/"),
                    response: response,
                    data: data,
                    extra: ["error": .string(String(describing: error))]
                )
            )
            return (response, data)
        }
    }

    func makeErrorChatResult(
        original: [String: Any],
        message: String,
        statusCode: Int?,
        errorPayload: [String: Any]
    ) throws -> Data {
        var envelope: [String: Any] = [:]
        envelope["id"] = original["id"] ?? UUID().uuidString
        envelope["object"] = original["object"] ?? "chat.completion"
        envelope["created"] = original["created"] ?? Int(Date().timeIntervalSince1970)
        envelope["model"] = original["model"] ?? ""

        var parts: [String] = [message]
        if let code = errorPayload["code"] {
            parts.append("code=\(code)")
        }
        if let metadata = errorPayload["metadata"] as? [String: Any] {
            if let provider = metadata["provider_name"] as? String {
                parts.append("provider=\(provider)")
            }
            if let detail = metadata["detail"] as? String, detail.isEmpty == false {
                parts.append(detail)
                if detail.lowercased().contains("access denied for this feature") {
                    parts.append("Model may not be enabled for this key; try another model")
                }
            } else if let raw = metadata["raw"] as? String, raw.isEmpty == false {
                parts.append(raw)
            }
        }
        let userMessage = "Error: " + parts.joined(separator: " | ")

        let choice: [String: Any] = [
            "index": 0,
            "message": [
                "role": "assistant",
                "content": userMessage
            ],
            "finish_reason": "error"
        ]

        envelope["choices"] = [choice]
        envelope["usage"] = original["usage"] ?? NSNull()

        return try JSONSerialization.data(withJSONObject: envelope)
    }

    private func responseMetadata(
        url: URL,
        response: URLResponse?,
        data: Data?,
        extra: Logger.Metadata = [:]
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "provider": .string(provider),
            "endpoint": .string(url.path)
        ]
        metadata.merge(extra) { _, new in new }

        if let http = response as? HTTPURLResponse {
            metadata["status"] = metadata["status"] ?? .stringConvertible(http.statusCode)
            if let contentType = headerValue("Content-Type", in: http) {
                metadata["contentType"] = .string(LogRedactor.truncate(contentType, maxLength: 200))
            }
            for key in ["request-id", "cf-ray", "traceparent"] {
                if let value = headerValue(key, in: http) {
                    metadata[key] = .string(LogRedactor.truncate(value, maxLength: 200))
                }
            }
        }

        if let data {
            let summary = LogRedactor.summarize(
                data,
                includePreview: LogRedactor.unsafeLogsEnabled
            )
            metadata.merge(summary.metadata) { _, new in new }
        }

        return metadata
    }

    private func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            guard
                let keyString = key as? String,
                keyString.caseInsensitiveCompare(name) == .orderedSame
            else { continue }
            if let string = value as? String { return string }
            return "\(value)"
        }
        return nil
    }
}
