import Foundation
import Logging
import OpenAI

extension OpenAICompatibleLlmCapability {
    func listModels(for kind: String) async throws -> [LlmModel] {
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
            let filteredModels = filteredModels(kind: kind, models: result.data)
            let prioritized = prioritizeModels(filteredModels.map(\.id).sorted())

            let models = prioritized.map { id in
                LlmModel(
                    id: id,
                    displayName: displayNames[id] ?? nil,
                    supportedInputs: .init(
                        text: supportByModel[id]?.text ?? .supported,
                        image: supportByModel[id]?.image ?? .unknown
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
                guard let id = model.id ?? model.model else { return nil }
                return (id, model.name)
            }
        )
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
            supportByModel[id] = modelSupportSnapshot(for: model)
        }
        return supportByModel
    }

    func modelSupportSnapshot(for model: OpenAIModel) -> LlmModelSupportSnapshot {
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
        return LlmModelSupportSnapshot(text: text, image: image)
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
            throw ProviderError.operationFailed("Invalid response")
        }

        guard (200..<300).contains(http.statusCode) else {
            logger.error(
                "grok_models_http_error",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "status": .stringConvertible(http.statusCode),
                    "body": .string(data.safeString)
                ])
            )
            throw ProviderError.operationFailed(httpErrorMessage(statusCode: http.statusCode, data: data))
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
                throw ProviderError.operationFailed("Empty model list")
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
            logger.error(
                "grok_models_decode_failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "error": .string(String(describing: error)),
                    "body": .string(data.safeString)
                ])
            )
            throw error
        }
    }

    func modelsURL(kind: String) throws -> URL {
        let base = snapshot.baseURL.nonEmpty
            ?? ProviderDefaults.LLM.OpenAICompatible.baseURL(for: kind.nonEmpty ?? "openai")
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: "\(trimmed)/models") else {
            throw ProviderError.operationFailed("Invalid base URL")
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
            throw ProviderError.operationFailed("Invalid response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.operationFailed(httpErrorMessage(statusCode: http.statusCode, data: data))
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)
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
        }

        let id: String?
        let name: String?
        let model: String?
        let architecture: Architecture?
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
