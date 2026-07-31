import Foundation
import Logging
import OpenAI

extension OpenAICompatibleLlmCapability {
    func listModels(for kind: String) async throws -> [LlmModel] {
        guard snapshot.isVisibleInCapabilitySetup else {
            throw AppError(code: .provider(.unsupportedOnIOS))
        }
        if kind == "lmstudio" {
            return try await performLMStudioListModels()
        }
        if kind == "grok" {
            return try await performGrokListModels(kind: kind)
        }
        return try await performStandardListModels(kind: kind)
    }

    func performStandardListModels(kind: String) async throws -> [LlmModel] {
        let client = try makeClient()
        let usesRelaxedParsing = Self.parsingOptions(for: kind).contains(.relaxed)
        let relaxedModels = await relaxedModelMetadata(kind: kind, usesRelaxedParsing: usesRelaxedParsing)
        let displayNames = displayNamesFromRelaxedModels(relaxedModels)
        let supportByModel = supportByModelForProvider(kind: kind, relaxedModels: relaxedModels)

        do {
            let result = try await client.models()
            let listableModels: [ModelResult]
            let isOMLX = result.data.contains {
                $0.ownedBy.caseInsensitiveCompare("omlx") == .orderedSame
            }
            if kind == "openai-compatible", isOMLX {
                let chatModelIDs = try await oMLXChatModelIDs()
                listableModels = result.data.filter { chatModelIDs.contains($0.id) }
            } else {
                listableModels = filteredModels(kind: kind, models: result.data)
            }
            let prioritized = prioritizeModels(listableModels.map(\.id).sorted())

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
            logger.debug(
                "Listing models",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelCount": Logger.MetadataValue.stringConvertible(models.count)
                ])
            )
            return models
        } catch {
            logger.error(
                "List models failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }

    func filteredModels(kind: String, models: [ModelResult]) -> [ModelResult] {
        guard kind == "openai" else { return models }
        let systemOnly = models.filter { $0.ownedBy == "system" }
        return systemOnly.isEmpty ? models : systemOnly
    }

    func relaxedModelMetadata(kind: String, usesRelaxedParsing: Bool) async -> [OpenAIModel]? {
        guard usesRelaxedParsing else { return nil }
        let token: String
        do {
            guard let resolved = try resolvedToken(for: kind), resolved.isEmpty == false else {
                logger.warning(
                    "relaxed model metadata token missing",
                    metadata: LogMetadataContext(snapshot: snapshot).metadata([
                        "providerKind": .string(kind)
                    ])
                )
                return nil
            }
            token = resolved
        } catch {
            logger.warning(
                "relaxed model metadata token resolution failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "providerKind": .string(kind),
                    "error": .string(String(describing: error))
                ])
            )
            return nil
        }
        do {
            return try await fetchModelsWithNames(token: token, kind: kind)
        } catch {
            logger.warning(
                "relaxed model metadata fetch/parse failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "providerKind": .string(kind),
                    "error": .string(String(describing: error))
                ])
            )
            return nil
        }
    }

    func displayNamesFromRelaxedModels(_ models: [OpenAIModel]?) -> [String: String?] {
        guard let models else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: models.compactMap { model -> (String, String?)? in
                guard let id = model.id ?? model.model ?? model.key else { return nil }
                return (id, model.displayName ?? model.name)
            }
        )
    }

    func performGrokListModels(kind: String) async throws -> [LlmModel] {
        let token = try requiredToken(for: kind)
        let url = try modelsURL(kind: kind)

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(AppEnvironment.shared.siteURL.absoluteString, forHTTPHeaderField: "HTTP-Referer")
        request.setValue(AppEnvironment.shared.appName, forHTTPHeaderField: "X-Title")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_invalid_response"
                ])
            )
        }

        guard (200..<300).contains(http.statusCode) else {
            logger.error(
                "grok_models_http_error",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "status": .stringConvertible(http.statusCode),
                    "body": .string(data.safeString)
                ])
            )
            throw AppError(
                code: AppError.fromStatusCode(http.statusCode).code,
                details: AppErrorDetails([
                    "provider_error": "models_http_error",
                    "provider_reason": httpErrorMessage(statusCode: http.statusCode, data: data),
                    "status_code": String(http.statusCode)
                ])
            )
        }

        do {
            let decoder = JSONDecoder()
            let decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)
            let entries = decoded.all
            let ids = entries.compactMap { $0.id ?? $0.model }
            guard ids.isEmpty == false else {
                logger.error(
                    "grok_models_empty",
                    metadata: LogMetadataContext(snapshot: snapshot).metadata([
                        "body": .string(data.safeString)
                    ])
                )
                throw AppError(
                    code: .provider(.emptyModelList),
                    details: AppErrorDetails([
                        "provider_error": "empty_model_list"
                    ])
                )
            }
            let prioritized = prioritizeModels(ids.sorted())
            let displayNames = Dictionary(
                uniqueKeysWithValues: entries.compactMap { entry -> (String, String?)? in
                    guard let id = entry.id ?? entry.model else { return nil }
                    return (id, entry.name)
                }
            )

            let models = prioritized.map { id in
                LlmModel(id: id, displayName: displayNames[id] ?? nil)
            }
            modelSupportCache = makeUnknownModelSupportCache(models: models)
            logger.debug(
                "Listing models (grok)",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelCount": Logger.MetadataValue.stringConvertible(models.count)
                ])
            )
            return models
        } catch {
            if let appError = error as? AppError {
                throw appError
            }
            logger.error(
                "grok_models_decode_failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "error": .string(String(describing: error)),
                    "body": .string(data.safeString)
                ])
            )
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
    }

    func modelsURL(kind: String) throws -> URL {
        if kind == "lmstudio" {
            return try lmStudioModelsURL()
        }

        let base = effectiveBaseURL(for: kind)
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: "\(trimmed)/models") else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": trimmed
                ])
            )
        }
        return url
    }

    func fetchModelsWithNames(token: String, kind: String) async throws -> [OpenAIModel] {
        try Task.checkCancellation()

        let url = try modelsURL(kind: kind)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(AppEnvironment.shared.siteURL.absoluteString, forHTTPHeaderField: "HTTP-Referer")
        request.setValue(AppEnvironment.shared.appName, forHTTPHeaderField: "X-Title")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_invalid_response"
                ])
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppError(
                code: AppError.fromStatusCode(http.statusCode).code,
                details: AppErrorDetails([
                    "provider_error": "models_http_error",
                    "provider_reason": httpErrorMessage(statusCode: http.statusCode, data: data),
                    "status_code": String(http.statusCode)
                ])
            )
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded: OpenAIModelListResponse
        do {
            decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
        return decoded.all
    }

    func prioritizeModels(_ models: [String]) -> [String] {
        let preferred: [String] = [
            "openai/gpt-5.1-chat",
            "gpt-5.1-chat"
        ]
        let preferredInList = preferred.compactMap { candidate in
            models.first { $0.caseInsensitiveCompare(candidate) == .orderedSame }
        }
        let remaining = models.filter { model in
            preferredInList.contains { $0.caseInsensitiveCompare(model) == .orderedSame } == false
        }
        return preferredInList + remaining
    }
}

struct OpenAIModelListResponse: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        struct Architecture: Decodable, Sendable {
            let inputModalities: [String]?

            private enum CodingKeys: String, CodingKey {
                case inputModalities
            }

            init(inputModalities: [String]? = nil) {
                self.inputModalities = inputModalities
            }

            init(from decoder: Decoder) throws {
                if let container = try? decoder.container(keyedBy: CodingKeys.self) {
                    inputModalities = try container.decodeIfPresent([String].self, forKey: .inputModalities)
                    return
                }
                if (try? decoder.singleValueContainer().decode(String.self)) != nil {
                    inputModalities = nil
                    return
                }
                inputModalities = nil
            }
        }

        struct Capabilities: Decodable, Sendable {
            let vision: Bool
            let trainedForToolUse: Bool

            private enum CodingKeys: String, CodingKey {
                case vision
                case trainedForToolUse
            }

            init(
                vision: Bool = false,
                trainedForToolUse: Bool = false
            ) {
                self.vision = vision
                self.trainedForToolUse = trainedForToolUse
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                vision = try container.decodeIfPresent(Bool.self, forKey: .vision) ?? false
                trainedForToolUse = try container.decodeIfPresent(Bool.self, forKey: .trainedForToolUse) ?? false
            }
        }

        let id: String?
        let name: String?
        let model: String?
        let type: String?
        let key: String?
        let displayName: String?
        let architecture: Architecture?
        let capabilities: Capabilities?

        init(
            id: String? = nil,
            name: String? = nil,
            model: String? = nil,
            type: String? = nil,
            key: String? = nil,
            displayName: String? = nil,
            architecture: Architecture? = nil,
            capabilities: Capabilities? = nil
        ) {
            self.id = id
            self.name = name
            self.model = model
            self.type = type
            self.key = key
            self.displayName = displayName
            self.architecture = architecture
            self.capabilities = capabilities
        }
    }

    let data: [Model]?
    let models: [Model]?

    var all: [Model] {
        if let data, let models {
            return data + models
        }
        return data ?? models ?? []
    }
}

typealias OpenAIModel = OpenAIModelListResponse.Model

extension OpenAICompatibleLlmCapability {
    func httpErrorMessage(statusCode: Int, data: Data) -> String {
        let generic = "Request failed"
        guard
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return generic }

        let candidates: [String?] = [
            json["error"] as? String,
            json["message"] as? String,
            (json["error"] as? [String: Any])?["error"] as? String,
            (json["error"] as? [String: Any])?["message"] as? String,
            (json["error"] as? [String: Any])?["detail"] as? String
        ]
        if let message = candidates.compactMap({ $0?.nonEmpty }).first {
            return message
        }
        return generic
    }
}
