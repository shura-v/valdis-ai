import Foundation
import Logging
import OpenAI

extension OpenAICompatibleLlmCapability {
    func middlewares(for kind: String) -> [OpenAIMiddleware] {
        guard kind == "openrouter" else { return [] }
        return [OpenAICompatibleOpenRouterMiddleware(logger: logger)]
    }
}

struct OpenAICompatibleOpenRouterMiddleware: OpenAIMiddleware {
    let logger: Logger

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
                    metadata: [
                        "path": .string(url.path),
                        "body": .string(data.safeString)
                    ]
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
                    metadata: [
                        "path": .string(url.path),
                        "status": .stringConvertible(statusCode ?? 0),
                        "message": .string(message),
                        "body": .string(data.safeString)
                    ]
                )
                return (response, patched)
            }

            if json["created"] == nil {
                json["created"] = Int(Date().timeIntervalSince1970)
                let patched = try JSONSerialization.data(withJSONObject: json)
                logger.debug(
                    "openai_compatible_response_patched_created",
                    metadata: [
                        "path": .string(url.path),
                        "body": .string(patched.safeString)
                    ]
                )
                return (response, patched)
            }

            return (response, data)
        } catch {
            logger.error(
                "openai_compatible_response_patch_failed",
                metadata: [
                    "path": .string(request.url?.path ?? ""),
                    "error": .string(String(describing: error)),
                    "body": .string(data.safeString)
                ]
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
}
