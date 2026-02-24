import Foundation
import Logging
import OpenAI

extension OpenAICompatibleLlmCapability {
    func lmStudioBaseURL(from raw: String) -> String {
        let fallback = ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL
            .normalizedURL(defaultScheme: "http")
        let normalized = (raw.nonEmpty ?? fallback)
            .normalizedURL(defaultScheme: "http")
        guard
            var components = URLComponents(string: normalized),
            components.host?.isEmpty == false
        else {
            return fallback
        }
        components.query = nil
        components.fragment = nil

        var path = components.percentEncodedPath
        while path.hasSuffix("/") && path.isEmpty == false {
            path.removeLast()
        }
        if path.hasSuffix("/v1") {
            path.removeLast(3)
            components.percentEncodedPath = path
        }
        return components.string ?? fallback
    }

    func lmStudioOpenAIBaseURL(from raw: String) -> String {
        let base = lmStudioBaseURL(from: raw)
        return appendLMStudioPath("/v1", to: base)
    }

    func lmStudioModelsURL() throws -> URL {
        let base = lmStudioBaseURL(from: snapshot.baseURL.nonEmpty ?? "")
        let full = appendLMStudioPath("/api/v1/models", to: base)
        guard let url = URL(string: full) else {
            throw ProviderError.operationFailed("Invalid base URL")
        }
        return url
    }

    private func appendLMStudioPath(_ suffix: String, to base: String) -> String {
        guard var components = URLComponents(string: base) else {
            return base + suffix
        }
        let currentPath = components.percentEncodedPath
        if currentPath.isEmpty || currentPath == "/" {
            components.percentEncodedPath = suffix
        } else if currentPath.hasSuffix("/") {
            components.percentEncodedPath = String(currentPath.dropLast()) + suffix
        } else {
            components.percentEncodedPath = currentPath + suffix
        }
        return components.string ?? (base + suffix)
    }

    func modelSupportSnapshotForLMStudio(model: OpenAIModel) -> LlmModelSupportSnapshot {
        let modelID = model.id ?? model.model ?? model.key ?? "unknown"
        guard let capabilities = model.capabilities else {
            logger.warning(
                "lmstudio model has no capabilities",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelId": .string(modelID)
                ])
            )
            return .unknown
        }

        let image: LlmModalitySupportState = capabilities.vision ? .supported : .unsupported
        let tools: LlmModalitySupportState = capabilities.trainedForToolUse ? .supported : .unsupported
        return LlmModelSupportSnapshot(text: .supported, image: image, tools: tools)
    }

    func performLMStudioListModels() async throws -> [LlmModel] {
        let request = try makeLMStudioModelsRequest()

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.operationFailed("Invalid response")
        }
        guard (200..<300).contains(http.statusCode) else {
            logger.error(
                "lmstudio_models_http_error",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "status": .stringConvertible(http.statusCode),
                    "body": .string(data.safeString)
                ])
            )
            throw ProviderError.operationFailed(httpErrorMessage(statusCode: http.statusCode, data: data))
        }
        logger.debug(
            "lmstudio_models_response",
            metadata: LogMetadataContext(snapshot: snapshot).metadata([
                "status": .stringConvertible(http.statusCode),
                "body": .string(data.safeString)
            ])
        )

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded: OpenAIModelListResponse
        do {
            decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)
        } catch {
            logger.debug(
                "lmstudio_models_decode_failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "status": .stringConvertible(http.statusCode),
                    "error": .string(String(describing: error)),
                    "body": .string(data.safeString)
                ])
            )
            throw error
        }
        let llmEntries = decoded.all.filter { $0.type?.lowercased() == "llm" }
        let ids = llmEntries.compactMap { $0.id ?? $0.model ?? $0.key }
        guard ids.isEmpty == false else {
            throw ProviderError.operationFailed("Empty model list")
        }

        let displayNames = Dictionary(
            uniqueKeysWithValues: llmEntries.compactMap { entry -> (String, String?)? in
                guard let id = entry.id ?? entry.model ?? entry.key else { return nil }
                return (id, entry.displayName ?? entry.name)
            }
        )
        let supportByModel = Dictionary(
            uniqueKeysWithValues: llmEntries.compactMap { entry -> (String, LlmModelSupportSnapshot)? in
                guard let id = entry.id ?? entry.model ?? entry.key else { return nil }
                return (id, modelSupportSnapshotForLMStudio(model: entry))
            }
        )
        let prioritized = prioritizeModels(ids.sorted())
        let models = prioritized.map { id in
            LlmModel(
                id: id,
                displayName: displayNames[id] ?? nil,
                supportedInputs: .init(
                    text: supportByModel[id]?.text ?? .supported,
                    image: supportByModel[id]?.image ?? .unknown,
                    tools: supportByModel[id]?.tools ?? .unknown
                )
            )
        }
        modelSupportCache = makeUnknownModelSupportCache(models: models)
        return models
    }

    func makeLMStudioModelsRequest() throws -> URLRequest {
        let url = try lmStudioModelsURL()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token = try resolvedToken(for: "lmstudio"), token.isEmpty == false {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

struct OpenAICompatibleLMStudioMiddleware: OpenAIMiddleware {
    let logger: Logger

    func intercept(response: URLResponse?, request: URLRequest, data: Data?) -> (response: URLResponse?, data: Data?) {
        guard
            let data,
            let url = request.url,
            url.path.hasSuffix("/chat/completions")
        else { return (response, data) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (response, data)
        }

        guard json["created"] == nil else {
            return (response, data)
        }

        var metadata: Logger.Metadata = [
            "provider": .string("LMStudio"),
            "endpoint": .string(url.path),
            "rawBody": .string(data.safeString)
        ]
        if let http = response as? HTTPURLResponse {
            metadata["status"] = .stringConvertible(http.statusCode)
            if let contentType = headerValue("Content-Type", in: http) {
                metadata["contentType"] = .string(LogRedactor.truncate(contentType, maxLength: 200))
            }
        }

        logger.error("openai_compatible_lmstudio_response_missing_created", metadata: metadata)
        return (response, data)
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
