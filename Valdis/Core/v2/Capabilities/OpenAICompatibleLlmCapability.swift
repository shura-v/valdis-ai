import Foundation
import Logging
import OpenAI

private typealias MetadataValue = Logger.MetadataValue

/// Stateless LLM capability for OpenAI-compatible HTTP providers (OpenAI, OpenRouter, etc.).
///
/// Uses Chat Completions (`/chat/completions`) with message history and supports relaxed parsing
/// for non-OpenAI hosts.
final actor OpenAICompatibleLlmCapability: LlmCapability {
    private struct LogMetadataContext: Sendable {
        let snapshot: ProviderSnapshot
        let conversationID: UUID?
        let responseID: UUID?

        init(
            snapshot: ProviderSnapshot,
            conversationID: UUID? = nil,
            responseID: UUID? = nil
        ) {
            self.snapshot = snapshot
            self.conversationID = conversationID
            self.responseID = responseID
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            if let conversationID {
                metadata["conversationId"] = .string(conversationID.uuidString)
            }
            if let responseID {
                metadata["responseId"] = .string(responseID.uuidString)
            }
            metadata["providerKind"] = .string(snapshot.kind.rawValue)
            metadata["connectionType"] = .string(snapshot.connectionType.rawValue)
            if snapshot.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(snapshot.baseURL)
            }
            return metadata
        }
    }

    private let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger = Logger(label: "Capabilities.OpenAICompatibleLlmCapability")
    private let promptBuilder = OpenAIPromptBuilder()

    private var conversationSequences: [UUID: Int] = [:]
    private var responseTasks: [UUID: Task<LlmResponseResult, Never>] = [:]
    private var pendingCancellations: Set<UUID> = []

    init(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient = .live,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.snapshot = snapshot
        self.keychain = keychain
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await performCreateResponse(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }
}

private extension OpenAICompatibleLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()

        let client = try makeClient()
        let logger = logger
        let snapshot = snapshot
        let kind = snapshot.params.openAICompatibleKind?.lowercased() ?? ""
        let usesRelaxedParsing = Self.parsingOptions(for: kind).contains(.relaxed)

        do {
            let result = try await client.models()
            let filteredModels: [ModelResult]
            if kind == "openai" {
                let systemOnly = result.data.filter { $0.ownedBy == "system" }
                filteredModels = systemOnly.isEmpty ? result.data : systemOnly
            } else {
                filteredModels = result.data
            }

            let prioritized = prioritizeModels(filteredModels.map(\.id).sorted())
            let displayNames: [String: String?]
            if usesRelaxedParsing, let fetched = try? await fetchModelsWithNames(token: resolvedToken()) {
                displayNames = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0.name) })
            } else {
                displayNames = [:]
            }

            let models = prioritized.map { id in
                LlmModel(id: id, displayName: displayNames[id] ?? nil)
            }
            logger.debug(
                "Listing models",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelCount": MetadataValue.stringConvertible(models.count)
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

    func performCreateResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try Task.checkCancellation()
        let promptEnvelope = request.promptEnvelope

        var startMetadata: Logger.Metadata = [
            "model": MetadataValue.string(request.modelID),
            "historyCount": MetadataValue.stringConvertible(request.history.count)
        ]
        if let promptEnvelope {
            startMetadata["systemPromptCount"] = MetadataValue.stringConvertible(promptEnvelope.systemPrompts.count)
            startMetadata["historyCount"] = MetadataValue.stringConvertible(promptEnvelope.history.count)
            if let numKeep = promptEnvelope.numKeepTokens {
                startMetadata["numKeepTokens"] = MetadataValue.stringConvertible(numKeep)
            }
        }
        logger.info(
            "Starting completion",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata(startMetadata)
        )

        let snapshot = snapshot
        let dateProvider = dateProvider
        let uuidProvider = uuidProvider
        let promptBuilder = promptBuilder
        let logger = logger
        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let nextSequence: @Sendable (UUID) async -> Int = { [self] conversationID in
            await self.nextSequence(for: conversationID)
        }

        let task = Task<LlmResponseResult, Never> { () async -> LlmResponseResult in
            let errorPayloadProvider: LlmResponseResultCollector.ErrorPayloadProvider = { message in
                RealtimeErrorPayload(message: message, details: errorDetails)
            }

            guard let promptEnvelope else {
                let failure = ConversationResponseFailedEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    error: errorPayloadProvider("Prompt envelope missing"),
                    updatedAt: dateProvider()
                )
                return .failed(failure)
            }

            let responseTextProvider: LlmResponseEventStreamBuilder.ResponseTextProvider = { request, promptEnvelope in
                try await self.makeCompletionText(
                    request: request,
                    promptEnvelope: promptEnvelope,
                    promptBuilder: promptBuilder,
                    logger: logger
                )
            }

            let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
                RealtimeErrorPayload(message: error.localizedDescription, details: errorDetails)
            }

            let builder = LlmResponseEventStreamBuilder(
                dateProvider: dateProvider,
                uuidProvider: uuidProvider,
                nextSequence: nextSequence,
                responseTextProvider: responseTextProvider,
                errorPayloadProvider: streamErrorPayloadProvider
            )
            let events = builder.streamResponseEvents(
                request: request,
                promptEnvelope: promptEnvelope
            )
            let collector = LlmResponseResultCollector(
                dateProvider: dateProvider,
                errorPayloadProvider: errorPayloadProvider
            )
            return await collector.collectResponse(from: events, request: request)
        }

        responseTasks[request.responseID] = task
        let result = await task.value
        responseTasks.removeValue(forKey: request.responseID)

        switch result {
        case .completed:
            return result

        case .cancelled:
            let cancelled = ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: dateProvider()
            )
            logger.info(
                "Completion cancelled",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata()
            )
            return .cancelled(cancelled)

        case let .failed(payload):
            logger.error(
                "Completion failed",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "error": .string(payload.error.message)
                ])
            )
            return .failed(payload)
        }
    }

    func makeCompletionText(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        promptBuilder: OpenAIPromptBuilder,
        logger: Logger
    ) async throws -> String {
        try Task.checkCancellation()
        let messages = promptBuilder.makeMessages(envelope: promptEnvelope)
        guard messages.isEmpty == false else {
            throw ProviderError.operationFailed("Empty chat payload")
        }

        let client = try makeClient()
        let maxOutputTokens = maxOutputTokens(from: request.params)
        var query = ChatQuery(
            messages: messages,
            model: request.modelID,
            maxCompletionTokens: maxOutputTokens
        )
        query.maxTokens = maxOutputTokens

        let result: ChatResult
        do {
            result = try await client.chats(query: query)
        } catch {
            let message: String
            if let decodingError = error as? DecodingError {
                message = "Decoding chat response failed: \(describe(decodingError: decodingError))"
            } else {
                message = "Chat request failed: \(error.localizedDescription)"
            }
            logger.error(
                "Chat completion failed",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "error": .string(message)
                ])
            )
            throw ProviderError.operationFailed(message)
        }

        if result.choices.first?.finishReason.lowercased() == "error" {
            let message = result.choices.first?.message.content?.nonEmpty
                ?? "Chat provider returned an error"
            logger.error(
                "Chat completion returned error payload",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "error": .string(message)
                ])
            )
            throw ProviderError.operationFailed(message)
        }

        let answer = result.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        logger.info(
            "Completion finished",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata([
                "tokenCount": MetadataValue.stringConvertible(result.usage?.totalTokens ?? 0)
            ])
        )

        guard answer.isEmpty == false else {
            throw ProviderError.operationFailed("Assistant returned empty content")
        }
        return answer
    }

    func cancel(taskFor responseID: UUID) async {
        if let task = responseTasks[responseID] {
            task.cancel()
        } else {
            pendingCancellations.insert(responseID)
        }
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }
}

private extension OpenAICompatibleLlmCapability {
    func makeClient() throws -> OpenAI {
        let token = try resolvedToken()
        guard let components = URLComponents(string: snapshot.baseURL), let host = components.host else {
            throw URLError(.badURL)
        }
        let scheme = components.scheme ?? "https"
        let port = components.port ?? (scheme == "http" ? 80 : 443)
        guard let kindRaw = snapshot.params.openAICompatibleKind?.lowercased(),
              kindRaw.isEmpty == false else {
            throw ProviderError.operationFailed("Missing OpenAI-compatible provider kind")
        }
        let isOpenRouter = kindRaw == "openrouter"
        let basePath = URLComponents(string: snapshot.baseURL)?.path.nonEmpty ?? "/"

        var headers: [String: String] = [:]
        if let referer = AppEnvironment.shared.siteURL.nonEmpty {
            headers["HTTP-Referer"] = referer
        }
        if let appTitle = AppEnvironment.shared.appName.nonEmpty {
            headers["X-Title"] = appTitle
        }

        let parsingOptions = Self.parsingOptions(for: kindRaw)

        let configuration = OpenAI.Configuration(
            token: token,
            host: host,
            port: port,
            scheme: scheme,
            basePath: basePath.hasPrefix("/") ? basePath : "/" + basePath,
            customHeaders: headers,
            parsingOptions: parsingOptions
        )
        let middleware = OpenAICompatibleMiddleware(logger: logger, isOpenRouter: isOpenRouter)
        return OpenAI(configuration: configuration, middlewares: [middleware])
    }

    func describe(decodingError: DecodingError) -> String {
        let codingPath = decodingError.codingPathDescription
        switch decodingError {
        case let .dataCorrupted(context):
            return "dataCorrupted: \(context.debugDescription); path=\(codingPath)"
        case let .keyNotFound(key, context):
            return "keyNotFound: \(key.stringValue); \(context.debugDescription); path=\(codingPath)"
        case let .valueNotFound(type, context):
            return "valueNotFound: \(type); \(context.debugDescription); path=\(codingPath)"
        case let .typeMismatch(type, context):
            return "typeMismatch: \(type); \(context.debugDescription); path=\(codingPath)"
        @unknown default:
            return "decodingError: \(decodingError.localizedDescription); path=\(codingPath)"
        }
    }
}

extension OpenAICompatibleLlmCapability {
    nonisolated func maxOutputTokens(from params: LLMParams?) -> Int {
        let defaultBudget = ProviderDefaults.LLM.OpenAICompatible.defaultContextBudgetTokens
        return (params ?? LLMParams()).sanitizedMaxOutputTokens(
            contextBudgetTokens: params?.contextBudgetTokens ?? defaultBudget,
            defaultContextBudgetTokens: defaultBudget
        )
    }

    nonisolated static func parsingOptions(for kind: String) -> ParsingOptions {
        kind.lowercased() == "openai" ? [] : .relaxed
    }

    func resolvedToken() throws -> String {
        let resolvedAuth = try snapshot.authCredentials.resolved(using: keychain)
        guard case let .bearer(token) = resolvedAuth else {
            throw ProviderError.operationFailed("Missing API key")
        }
        return token
    }

    private func fetchModelsWithNames(token: String) async throws -> [OpenAIModel] {
        try Task.checkCancellation()

        let basePath = snapshot.baseURL.nonEmpty ?? ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL
        var trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: "\(trimmed)/models") else {
            throw ProviderError.operationFailed("Invalid base URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let referer = AppEnvironment.shared.siteURL.nonEmpty {
            request.setValue(referer, forHTTPHeaderField: "HTTP-Referer")
        }
        if let appTitle = AppEnvironment.shared.appName.nonEmpty {
            request.setValue(appTitle, forHTTPHeaderField: "X-Title")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.operationFailed("Invalid response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.operationFailed("Model list failed (\(http.statusCode))")
        }

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)
        return decoded.data
    }
}

private struct OpenAIModelListResponse: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        let id: String
        let name: String?
    }

    let data: [Model]
}

private typealias OpenAIModel = OpenAIModelListResponse.Model

private extension DecodingError {
    var codingPathDescription: String {
        switch self {
        case let .dataCorrupted(context),
             let .keyNotFound(_, context),
             let .valueNotFound(_, context),
             let .typeMismatch(_, context):
            return context.codingPath.codingPathDescription
        @unknown default:
            return "<unknown>"
        }
    }
}

private extension Array where Element == CodingKey {
    var codingPathDescription: String {
        guard isEmpty == false else { return "<root>" }
        return map { $0.stringValue }.joined(separator: ".")
    }
}

private extension OpenAICompatibleLlmCapability {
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

private struct OpenAICompatibleMiddleware: OpenAIMiddleware {
    let logger: Logger
    let isOpenRouter: Bool

    func intercept(response: URLResponse?, request: URLRequest, data: Data?) -> (response: URLResponse?, data: Data?) {
        guard
            isOpenRouter,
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

    private func makeErrorChatResult(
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

private extension Data {
    var safeString: String {
        let text = String(data: self, encoding: .utf8) ?? "<non-utf8>"
        let maxLength = 2048
        if text.count <= maxLength { return text }
        let prefix = text.prefix(maxLength)
        return "\(prefix)…"
    }
}

// MARK: - Prompt builder

private struct OpenAIPromptBuilder: LlmPromptBuilder {
    func makeMessages(envelope: PromptEnvelope) -> [ChatQuery.ChatCompletionMessageParam] {
        var messages: [ChatQuery.ChatCompletionMessageParam] = []

        for system in envelope.systemPrompts {
            messages.append(
                .system(
                    .init(
                        content: .textContent(system.content)
                    )
                )
            )
        }

        for chunk in envelope.history {
            switch chunk.role {
            case .system:
                messages.append(
                    .system(
                        .init(
                            content: .textContent(chunk.content)
                        )
                    )
                )
            case .user:
                messages.append(
                    .user(
                        .init(
                            content: .contentParts([
                                .text(.init(text: chunk.content))
                            ])
                        )
                    )
                )
            case .assistant:
                messages.append(
                    .assistant(
                        .init(
                            content: .textContent(chunk.content)
                        )
                    )
                )
            }
        }

        return messages
    }
}
