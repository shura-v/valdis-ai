import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

/// Native v2 capability for Ollama HTTP providers.
///
/// Translates provider-level requests into REST calls and exposes normalized
/// inference events upstream.
final actor OllamaLlmCapability: ToolLoopContinuingLlmCapability {
    private enum EventTaskRegistration {
        case started
        case cancelledBeforeStart
        case duplicateInFlight
    }

    struct NetworkClient: Sendable {
        var data: @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse)
        var stream: @Sendable (_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)

        init(
            data: @escaping @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse),
            stream: @escaping @Sendable (_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)
        ) {
            self.data = data
            self.stream = stream
        }
    }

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

    private struct TagsResponse: Decodable, Sendable {
        struct Tag: Decodable, Sendable {
            struct Details: Decodable, Sendable {
                let family: String?
                let parameterSize: String?
                let quantizationLevel: String?
            }

            let name: String
            let details: Details?
        }
        let models: [Tag]
    }

    private struct ShowRequest: Encodable, Sendable {
        let model: String
    }

    private struct ShowResponse: Decodable, Sendable {
        let capabilities: [String]?
    }

    private struct ChatOptions: Encodable, Sendable {
        let num_keep: Int?
        let num_predict: Int?
        let temperature: Double?

        private enum CodingKeys: String, CodingKey {
            case num_keep = "num_keep"
            case num_predict = "num_predict"
            case temperature = "temperature"
        }
    }

    private struct ChatRequest: Encodable, Sendable {
        struct Tool: Encodable, Sendable {
            struct Function: Encodable, Sendable {
                let name: String
                let description: String
                let parameters: JSONValue
            }

            let type: String
            let function: Function
        }

        let model: String
        let messages: [OllamaPromptBuilder.Message]
        let tools: [Tool]?
        let stream: Bool
        let options: ChatOptions?
        let think: Bool
    }

    private struct UnloadRequest: Encodable, Sendable {
        let model: String
        let prompt: String
        let keepAlive: Int

        private enum CodingKeys: String, CodingKey {
            case model
            case prompt
            case keepAlive = "keep_alive"
        }
    }

    private let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private let networkClient: NetworkClient
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger = Logger(label: "Capabilities.OllamaLlmCapability")
    private let promptBuilder: OllamaPromptBuilder
    private let storageAttachments: StorageAttachmentsClient
    private let attachmentBinaryResolver: AttachmentBinaryResolver
    private let attachmentPayloadEncoders: AttachmentPayloadEncoders
    private let isCloudProviderBootstrapEnabled: @Sendable () -> Bool

    private var conversationSequences: [UUID: Int] = [:]
    private var responseEventTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingCancellations: Set<UUID> = []
    private var modelSupportCache: [String: LlmModelSupportSnapshot] = [:]

    init(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient = .live,
        networkClient: NetworkClient = .live(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        promptBuilder: OllamaPromptBuilder = .init(),
        storageAttachments: StorageAttachmentsClient = .unimplemented,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults,
        isCloudProviderBootstrapEnabled: @escaping @Sendable () -> Bool = {
            OllamaLlmCapability.cloudProviderBootstrapEnabledByBuildFlag()
        }
    ) {
        self.snapshot = snapshot
        self.keychain = keychain
        self.networkClient = networkClient
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.promptBuilder = promptBuilder
        self.storageAttachments = storageAttachments
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentPayloadEncoders = attachmentPayloadEncoders
        self.isCloudProviderBootstrapEnabled = isCloudProviderBootstrapEnabled
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try await performCreateResponseEvents(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }

    nonisolated func unloadModel(_ modelID: String) async throws {
        try await performUnloadModel(modelID)
    }

    func makeToolResultMessage(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> OllamaPromptBuilder.Message {
        try toolResultMessage(for: toolCall, result: result)
    }

    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        let imageBase64ByAttachmentID = try await imageBase64ByAttachmentID(
            for: promptEnvelope.history,
            requestContext: requestContext
        )
        var messages = promptBuilder.makeMessages(
            envelope: promptEnvelope,
            imageBase64ByAttachmentID: imageBase64ByAttachmentID
        )
        for round in rounds {
            messages.append(
                .init(
                    role: .assistant,
                    content: round.leadingText ?? "",
                    toolCalls: round.toolCalls.map { toolCall in
                        .init(function: .init(name: toolCall.toolName, arguments: toolCall.arguments))
                    }
                )
            )
            for (toolCall, toolResult) in zip(round.toolCalls, round.toolResults) {
                messages.append(try toolResultMessage(for: toolCall, result: toolResult))
            }
        }

        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let decoded = try await fetchChatResponse(
            request: request,
            promptEnvelope: promptEnvelope,
            messages: messages,
            requestContext: requestContext,
            runtimeTools: Self.ollamaTools(from: request.tools)
        )
        let outputAttachmentIDs = try await Self.persistOutputImages(
            decoded.message.images,
            conversationID: request.conversationID,
            createdAt: dateProvider(),
            idProvider: uuidProvider,
            storageAttachments: storageAttachments
        )
        let providerEvents = await providerStepResults(
            from: decoded,
            outputAttachmentIDs: outputAttachmentIDs,
            request: request,
            errorDetails: errorDetails,
            logger: logger
        )
        let builder = LlmResponseEventStreamBuilder(
            dateProvider: dateProvider,
            uuidProvider: uuidProvider,
            nextSequence: { [self] conversationID in
                await self.nextSequence(for: conversationID)
            },
            providerStepProvider: { _, _ in providerEvents },
            errorPayloadProvider: { error in
                self.streamAppError(from: error).realtimePayload(extraDetails: errorDetails)
            }
        )
        return builder.streamResponseEvents(request: request, promptEnvelope: promptEnvelope)
    }
}

private extension OllamaLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()
        let context = LogMetadataContext(snapshot: snapshot)
        logger.debug("Listing models", metadata: context.metadata())

        guard let urlRequest = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/tags",
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
            keychain: keychain
        ) else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": snapshot.baseURL
                ])
            )
        }

        let (data, response) = try await networkClient.data(urlRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_invalid_response"
                ])
            )
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded: TagsResponse
        do {
            decoded = try decoder.decode(TagsResponse.self, from: data)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "models_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
        let sortedTags = filteredVisibleTags(decoded.models).sorted(by: { $0.name < $1.name })
        var models: [LlmModel] = []
        var supportByModelID: [String: LlmModelSupportSnapshot] = [:]
        models.reserveCapacity(sortedTags.count)
        supportByModelID.reserveCapacity(sortedTags.count)
        for tag in sortedTags {
            let support = try await fetchModelSupport(modelID: tag.name)
            supportByModelID[tag.name] = support
            models.append(
                LlmModel(
                    id: tag.name,
                    displayName: displayName(for: tag),
                    supportedInputs: .init(text: support.text, image: support.image)
                )
            )
        }
        modelSupportCache = supportByModelID
        logger.debug(
            "Models received",
            metadata: context.metadata([
                "modelCount": MetadataValue.stringConvertible(models.count)
            ])
        )
        return models
    }

    private func filteredVisibleTags(_ tags: [TagsResponse.Tag]) -> [TagsResponse.Tag] {
        guard isCloudProviderBootstrapEnabled() == false else { return tags }
        return tags.filter { $0.name.hasSuffix(":cloud") == false }
    }

    func fetchModelSupport(modelID: String) async throws -> LlmModelSupportSnapshot {
        let payload = ShowRequest(model: modelID)
        let payloadData = try JSONEncoder().encode(payload)
        guard let request = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/show",
            method: "POST",
            body: payloadData,
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
            keychain: keychain
        ) else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": snapshot.baseURL
                ])
            )
        }
        let (data, response) = try await networkClient.data(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "model_support_invalid_response",
                    "model_id": modelID
                ])
            )
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let show: ShowResponse
        do {
            show = try decoder.decode(ShowResponse.self, from: data)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "model_support_decode_failed",
                    "model_id": modelID,
                    "provider_reason": String(describing: error)
                ])
            )
        }
        guard let capabilities = show.capabilities else {
            return .unknown
        }
        let normalized = Set(capabilities.map { $0.lowercased() })
        let text: LlmModalitySupportState = .supported
        let image: LlmModalitySupportState = normalized.contains("vision") ? .supported : .unsupported
        let tools: LlmModalitySupportState = normalized.contains("tools") ? .supported : .unsupported
        return LlmModelSupportSnapshot(text: text, image: image, tools: tools)
    }

    private func fetchChatResponse(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        messages: [OllamaPromptBuilder.Message],
        requestContext: LogMetadataContext,
        runtimeTools: [ChatRequest.Tool]?
    ) async throws -> OllamaChatResponse {
        guard messages.isEmpty == false else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: AppErrorDetails([
                    "provider_error": "empty_chat_payload"
                ])
            )
        }

        let maxOutputTokens = maxOutputTokens(from: request.params)
        let temperature = temperature(from: request.params)
        let chatOptions = Self.makeChatOptions(
            numKeepTokens: promptEnvelope.numKeepTokens,
            maxOutputTokens: maxOutputTokens,
            temperature: temperature
        )
        let chatPayload = ChatRequest(
            model: request.modelID,
            messages: messages,
            tools: runtimeTools,
            stream: false,
            options: chatOptions,
            think: false,
        )

        let encoder = JSONEncoder()
        let body = try encoder.encode(chatPayload)

        if logger.logLevel <= .debug {
            let summary = LogRedactor.summarize(
                body,
                includePreview: LogRedactor.unsafeLogsEnabled
            )
            logger.debug(
                "Ollama request payload",
                metadata: requestContext.metadata(summary.metadata)
            )
        }

        guard let chatRequest = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/chat",
            method: "POST",
            body: body,
            timeout: ProviderDefaults.LLM.responseTimeout(providerKind: .ollama),
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
            keychain: keychain
        ) else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": snapshot.baseURL
                ])
            )
        }

        try Task.checkCancellation()

        let (data, response) = try await networkClient.data(chatRequest)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "chat_invalid_response"
                ])
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = bodyText?.isEmpty == false
                ? bodyText!
                : "HTTP \(http.statusCode)"
            throw AppError(
                code: AppError.fromStatusCode(http.statusCode).code,
                details: AppErrorDetails([
                    "provider_error": "chat_http_error",
                    "provider_reason": message,
                    "status_code": String(http.statusCode)
                ])
            )
        }

        if logger.logLevel <= .debug {
            let summary = LogRedactor.summarize(
                data,
                includePreview: LogRedactor.unsafeLogsEnabled
            )
            logger.debug(
                "Ollama response payload",
                metadata: requestContext.metadata(summary.metadata)
            )
        }

        try Task.checkCancellation()
        do {
            return try JSONDecoder().decode(OllamaChatResponse.self, from: data)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "chat_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
    }

    private func displayName(for tag: TagsResponse.Tag) -> String? {
        guard let details = tag.details else { return nil }

        let size = details.parameterSize?.trimmingCharacters(in: .whitespacesAndNewlines)

        var infoParts: [String] = []
        if let size, size.isEmpty == false {
            infoParts.append(size)
        }

        var components: [String] = [
            tag.name
        ]
        if infoParts.isEmpty == false {
            components.append("(\(infoParts.joined(separator: ", ")))")
        }
        return components.joined(separator: " ")
    }

    func performUnloadModel(_ modelID: String) async throws {
        try Task.checkCancellation()
        let context = LogMetadataContext(snapshot: snapshot)
        let metadata = context.metadata(["modelId": .string(modelID)])
        logger.info("Requesting model unload", metadata: metadata)

        let payload = UnloadRequest(model: modelID, prompt: "", keepAlive: 0)
        let payloadData = try JSONEncoder().encode(payload)

        guard let urlRequest = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/generate",
            method: "POST",
            body: payloadData,
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
            keychain: keychain
        ) else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": snapshot.baseURL
                ])
            )
        }

        let (_, response) = try await networkClient.data(urlRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "unload_invalid_response",
                    "model_id": modelID
                ])
            )
        }

        logger.info("Model unload completed", metadata: metadata)
    }

    func performCreateResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try Task.checkCancellation()

        guard let promptEnvelope = request.promptEnvelope else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: AppErrorDetails([
                    "provider_error": "missing_prompt_envelope"
                ])
            )
        }
        let supportSnapshot = modelSupportCache[request.modelID] ?? .unknown
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        var startMetadata: Logger.Metadata = [
            "model": MetadataValue.string(request.modelID),
            "historyCount": MetadataValue.stringConvertible(request.history.count),
            "modelSupportImage": MetadataValue.string(supportSnapshot.image.rawValue),
            "modelSupportTools": MetadataValue.string(supportSnapshot.tools.rawValue)
        ]
        startMetadata["systemPromptCount"] = MetadataValue.stringConvertible(promptEnvelope.systemPrompts.count)
        startMetadata["historyCount"] = MetadataValue.stringConvertible(promptEnvelope.history.count)
        if let numKeep = promptEnvelope.numKeepTokens {
            startMetadata["numKeepTokens"] = MetadataValue.stringConvertible(numKeep)
        }
        logger.info("Starting completion", metadata: requestContext.metadata(startMetadata))

        let runtimeTools: [ChatRequest.Tool]? = supportSnapshot.tools == .unsupported
            ? nil
            : Self.ollamaTools(from: request.tools)
        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]

        let providerStepProvider: LlmResponseEventStreamBuilder.ProviderStepProvider = { request, promptEnvelope in
            do {
                let imageBase64ByAttachmentID = try await self.imageBase64ByAttachmentID(
                    for: promptEnvelope.history,
                    requestContext: requestContext
                )
                let messages = self.promptBuilder.makeMessages(
                    envelope: promptEnvelope,
                    imageBase64ByAttachmentID: imageBase64ByAttachmentID
                )
                guard messages.isEmpty == false else {
                    throw AppError(
                        code: .inference(.invalidRequest),
                        details: AppErrorDetails([
                            "provider_error": "empty_chat_payload"
                        ])
                    )
                }

                let maxOutputTokens = self.maxOutputTokens(from: request.params)
                let temperature = self.temperature(from: request.params)
                let chatOptions = Self.makeChatOptions(
                    numKeepTokens: promptEnvelope.numKeepTokens,
                    maxOutputTokens: maxOutputTokens,
                    temperature: temperature
                )
                let chatPayload = ChatRequest(
                    model: request.modelID,
                    messages: messages,
                    tools: runtimeTools,
                    stream: false,
                    options: chatOptions,
                    think: false
                )

                let encoder = JSONEncoder()
                let body = try encoder.encode(chatPayload)

                guard let chatRequest = Self.makeRequest(
                    baseURL: self.snapshot.baseURL,
                    path: "/api/chat",
                    method: "POST",
                    body: body,
                    timeout: ProviderDefaults.LLM.responseTimeout(providerKind: .ollama),
                    authKind: self.snapshot.authKind,
                    credentials: self.snapshot.authCredentials,
                    keychain: self.keychain
                ) else {
                    throw AppError(
                        code: .provider(.invalidBaseURL),
                        details: AppErrorDetails([
                            "provider_error": "invalid_base_url",
                            "provider_base_url": self.snapshot.baseURL
                        ])
                    )
                }

                let (data, response) = try await self.networkClient.data(chatRequest)
                guard let http = response as? HTTPURLResponse else {
                    throw AppError(
                        code: .provider(.invalidResponse),
                        details: AppErrorDetails([
                            "provider_error": "chat_invalid_response"
                        ])
                    )
                }
                guard (200..<300).contains(http.statusCode) else {
                    let bodyText = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let message = bodyText?.isEmpty == false ? bodyText! : "HTTP \(http.statusCode)"
                    throw AppError(
                        code: AppError.fromStatusCode(http.statusCode).code,
                        details: AppErrorDetails([
                            "provider_error": "chat_http_error",
                            "provider_reason": message,
                            "status_code": String(http.statusCode)
                        ])
                    )
                }

                let decoded: OllamaChatResponse
                do {
                    decoded = try JSONDecoder().decode(OllamaChatResponse.self, from: data)
                } catch {
                    throw AppError(
                        code: .provider(.invalidResponse),
                        details: AppErrorDetails([
                            "provider_error": "chat_decode_failed",
                            "provider_reason": String(describing: error)
                        ])
                    )
                }
                let outputAttachmentIDs = try await Self.persistOutputImages(
                    decoded.message.images,
                    conversationID: request.conversationID,
                    createdAt: self.dateProvider(),
                    idProvider: self.uuidProvider,
                    storageAttachments: self.storageAttachments
                )
                return await self.providerStepResults(
                    from: decoded,
                    outputAttachmentIDs: outputAttachmentIDs,
                    request: request,
                    errorDetails: errorDetails,
                    logger: self.logger
                )
            } catch {
                if error is CancellationError {
                    throw error
                }
                throw error
            }
        }
        let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
            self.streamAppError(from: error).realtimePayload(extraDetails: errorDetails)
        }
        let stream = AsyncStream<InferenceEvent> { continuation in
            let startSignal = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let task = Task<Void, Never> {
                var iterator = startSignal.stream.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    return
                }
                try? Task.checkCancellation()

                let builder = LlmResponseEventStreamBuilder(
                    dateProvider: self.dateProvider,
                    uuidProvider: self.uuidProvider,
                    nextSequence: { [self] conversationID in
                        await self.nextSequence(for: conversationID)
                    },
                    providerStepProvider: providerStepProvider,
                    errorPayloadProvider: streamErrorPayloadProvider
                )
                let built = builder.streamResponseEvents(request: request, promptEnvelope: promptEnvelope)
                var didEmitTerminal = false
                for await event in built {
                    if event.isTerminal {
                        didEmitTerminal = true
                    }
                    continuation.yield(event)
                }
                if Task.isCancelled, didEmitTerminal == false {
                    continuation.yield(
                        .cancelled(
                            self.makeCancelledEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID
                            )
                        )
                    )
                }
                continuation.finish()
                self.clearEventTask(for: request.responseID)
            }

            continuation.onTermination = { _ in
                startSignal.continuation.finish()
                task.cancel()
                Task<Void, Never> {
                    await self.clearEventTask(for: request.responseID)
                }
            }

            Task<Void, Never> {
                let registration = await self.registerEventTask(task, for: request.responseID)
                switch registration {
                case .started:
                    startSignal.continuation.yield(())
                    startSignal.continuation.finish()
                case .cancelledBeforeStart:
                    startSignal.continuation.finish()
                    task.cancel()
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                updatedAt: self.dateProvider()
                            )
                        )
                    )
                    continuation.finish()
                case .duplicateInFlight:
                    startSignal.continuation.finish()
                    task.cancel()
                    let payload = AppError(
                        code: .inference(.concurrentRequests),
                        details: AppErrorDetails([
                            "provider_error": "response_already_in_flight",
                            "response_id": request.responseID.uuidString
                        ])
                    ).realtimePayload(
                        extraDetails: [
                            "providerKind": self.snapshot.kind.rawValue,
                            "connectionType": self.snapshot.connectionType.rawValue
                        ]
                    )
                    continuation.yield(
                        .failed(
                            ConversationResponseFailedEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                error: payload,
                                updatedAt: self.dateProvider()
                            )
                        )
                    )
                    continuation.finish()
                }
            }
        }
        return stream
    }

    private func imageBase64ByAttachmentID(
        for historyChunks: [PromptChunk],
        requestContext: LogMetadataContext
    ) async throws -> [UUID: String] {
        guard attachmentPayloadEncoders.canEncode(.image) else { return [:] }
        let attachmentIDs = historyImageAttachmentIDs(historyChunks)
        guard attachmentIDs.isEmpty == false else { return [:] }
        logger.info(
            "Image context selected",
            metadata: requestContext.metadata([
                "historyChunkCount": .stringConvertible(historyChunks.count),
                "selectedAttachmentCount": .stringConvertible(attachmentIDs.count)
            ])
        )
        let resolved = try await attachmentBinaryResolver.resolve(attachmentIDs)
        logger.info(
            "Image binaries resolved",
            metadata: requestContext.metadata([
                "resolvedImageCount": .stringConvertible(resolved.filter { $0.kind == .image }.count),
                "resolvedTotalCount": .stringConvertible(resolved.count)
            ])
        )

        let encoded = try attachmentPayloadEncoders.encodeImagePayloads(
            resolved,
            config: .ollama
        )
        logger.info(
            "Image binaries encoded",
            metadata: requestContext.metadata([
                "encodedImageCount": .stringConvertible(encoded.count),
                "encodedMimeSummary": .string(encodedMimeSummary(encoded))
            ])
        )

        var payloadByID: [UUID: String] = [:]
        payloadByID.reserveCapacity(encoded.count)
        for payload in encoded {
            payloadByID[payload.id] = payload.bytes.base64EncodedString()
        }
        logger.info(
            "Ollama image parts prepared",
            metadata: requestContext.metadata([
                "imagePartCount": .stringConvertible(payloadByID.count)
            ])
        )
        return payloadByID
    }

    private func encodedMimeSummary(_ encoded: [EncodedImagePayload]) -> String {
        var counts: [String: Int] = [:]
        for payload in encoded {
            counts[payload.mimeType, default: 0] += 1
        }
        return counts
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
    }

    func toolResultMessage(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> OllamaPromptBuilder.Message {
        _ = toolCall
        return .init(
            role: .tool,
            content: try ToolExecutionOutputEncoder.string(from: result.output)
        )
    }

    func historyImageAttachmentIDs(_ historyChunks: [PromptChunk]) -> [UUID] {
        var tailUserChunks: [PromptChunk] = []
        tailUserChunks.reserveCapacity(historyChunks.count)
        for chunk in historyChunks.reversed() {
            guard chunk.role == .user else { break }
            tailUserChunks.append(chunk)
        }

        var ids: [UUID] = []
        ids.reserveCapacity(tailUserChunks.count)
        for chunk in tailUserChunks.reversed() {
            ids.append(contentsOf: chunk.attachmentIDs)
        }
        if ids.count > 10 {
            return Array(ids.suffix(10))
        }
        return ids
    }

    private static func ollamaTools(from definitions: [ToolDefinitionDTO]) -> [ChatRequest.Tool]? {
        let tools = definitions
            .filter(\.enabled)
            .map { definition in
                ChatRequest.Tool(
                    type: "function",
                    function: .init(
                        name: definition.name,
                        description: definition.description,
                        parameters: definition.input_schema
                    )
                )
            }
        return tools.isEmpty ? nil : tools
    }
}

extension OllamaLlmCapability: SummarizingLlmCapability {
    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )

        let messages = promptBuilder.makeMessages(envelope: promptEnvelope)
        let maxOutputTokens = maxOutputTokens(from: request.params)
        let temperature = temperature(from: request.params)
        let chatOptions = Self.makeChatOptions(
            numKeepTokens: promptEnvelope.numKeepTokens,
            maxOutputTokens: maxOutputTokens,
            temperature: temperature
        )
        let chatPayload = ChatRequest(
            model: request.modelID,
            messages: messages,
            tools: nil,
            stream: false,
            options: chatOptions,
            think: false
        )

        guard let chatRequest = Self.makeRequest(
            baseURL: snapshot.baseURL,
            path: "/api/chat",
            method: "POST",
            body: try JSONEncoder().encode(chatPayload),
            timeout: ProviderDefaults.LLM.responseTimeout(providerKind: .ollama),
            authKind: snapshot.authKind,
            credentials: snapshot.authCredentials,
            keychain: keychain
        ) else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider_error": "invalid_base_url",
                    "provider_base_url": snapshot.baseURL
                ])
            )
        }

        let (data, response) = try await networkClient.data(chatRequest)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "summary_invalid_response"
                ])
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = bodyText?.isEmpty == false
                ? bodyText!
                : "HTTP \(http.statusCode)"
            throw AppError(
                code: AppError.fromStatusCode(http.statusCode).code,
                details: AppErrorDetails([
                    "provider_error": "summary_http_error",
                    "provider_reason": message,
                    "status_code": String(http.statusCode)
                ])
            )
        }

        if logger.logLevel <= .debug {
            let summary = LogRedactor.summarize(
                data,
                includePreview: LogRedactor.unsafeLogsEnabled
            )
            logger.debug(
                "Ollama response payload",
                metadata: requestContext.metadata(summary.metadata)
            )
        }

        let decoded: OllamaChatResponse
        do {
            decoded = try JSONDecoder().decode(OllamaChatResponse.self, from: data)
        } catch {
            throw AppError(
                code: .provider(.invalidResponse),
                details: AppErrorDetails([
                    "provider_error": "summary_decode_failed",
                    "provider_reason": String(describing: error)
                ])
            )
        }
        let content = decoded.message.content.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard content.isEmpty == false else {
            throw emptyAssistantContentError(
                response: decoded,
                providerError: "empty_summary_content"
            )
        }
        logger.debug(
            "Summarization completed",
            metadata: requestContext.metadata()
        )
        return content
    }
}

extension OllamaLlmCapability {
    func providerStepResults(
        from response: OllamaChatResponse,
        outputAttachmentIDs: [UUID],
        request: LlmInferenceRequest,
        errorDetails: [String: String],
        logger: Logger
    ) async -> AsyncStream<LlmResponseEventStreamBuilder.ProviderStepResult> {
        let content = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedToolCalls = toolCalls(from: response, enabledTools: request.tools)
        let parsedToolNames = parsedToolCalls.map(\.toolName).joined(separator: ",")
        let nativeToolNames = response.message.toolCalls
            .map(\.function.name)
            .joined(separator: ",")
        let enabledToolNames = request.tools
            .filter(\.enabled)
            .map(\.name)
            .joined(separator: ",")
        let leadingText = parsedToolCalls.isEmpty == false && response.message.toolCalls.isEmpty
            ? ""
            : content

        logger.info(
            "Completion finished",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata([
                "tokenCount": MetadataValue.stringConvertible(response.evalCount ?? 0),
                "outputImageCount": MetadataValue.stringConvertible(outputAttachmentIDs.count),
                "toolCallCount": MetadataValue.stringConvertible(parsedToolCalls.count),
                "toolNames": .string(parsedToolNames),
                "nativeToolNames": .string(nativeToolNames),
                "enabledToolNames": .string(enabledToolNames),
                "doneReason": .string(response.doneReason ?? ""),
                "hasThinking": .string(response.message.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "false" : "true")
            ])
        )

        if parsedToolCalls.isEmpty == false {
            return ProviderToolCallEventBridge.stream(
                leadingText: leadingText,
                toolCalls: parsedToolCalls,
                uuidProvider: uuidProvider,
                failurePayload: ProviderToolCallEventBridge.unavailableFailurePayload(
                    provider: "ollama",
                    toolCalls: parsedToolCalls,
                    fallbackDetails: errorDetails
                )
            )
        }

        guard content.isEmpty == false || outputAttachmentIDs.isEmpty == false else {
            let diagnostics = emptyContentDiagnostics(for: response.message.content)
            logger.error(
                "Ollama returned empty assistant content",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "doneReason": .string(response.doneReason ?? ""),
                    "rawContentLength": MetadataValue.stringConvertible(diagnostics.rawLength),
                    "trimmedContentLength": MetadataValue.stringConvertible(diagnostics.trimmedLength),
                    "containsAlphanumerics": .string(diagnostics.containsAlphanumerics ? "true" : "false"),
                    "scalarPreview": .string(diagnostics.scalarPreview),
                    "escapedPreview": .string(diagnostics.escapedPreview)
                ])
            )
            let failurePayload = emptyAssistantContentPayload(
                response: response,
                providerError: "empty_response_content",
                extraDetails: errorDetails
            )
            return AsyncStream { continuation in
                continuation.yield(.failed(failurePayload))
                continuation.finish()
            }
        }

        return AsyncStream { continuation in
            continuation.yield(
                .completed(
                    .init(
                        text: content,
                        attachmentIDs: outputAttachmentIDs
                    )
                )
            )
            continuation.finish()
        }
    }

    func toolCalls(
        from response: OllamaChatResponse,
        enabledTools: [ToolDefinitionDTO] = []
    ) -> [ProviderToolCallPayload] {
        if response.message.toolCalls.isEmpty == false {
            return response.message.toolCalls.enumerated().map { index, toolCall in
                ProviderToolCallPayload(
                    id: "ollama-tool-call-\(index)",
                    toolName: toolCall.function.name,
                    arguments: toolCall.function.arguments
                )
            }
        }

        guard let fallback = textualToolCall(
            from: response.message.content,
            enabledTools: enabledTools
        ) else {
            return []
        }

        return [fallback]
    }

    nonisolated func streamAppError(from error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        if let appError = (error as? any AppErrorConvertible)?.appError {
            return appError
        }
        return AppError.from(error)
    }

    func emptyAssistantContentError(
        response: OllamaChatResponse,
        providerError: String
    ) -> AppError {
        let thinking = response.message.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        let doneReason = response.doneReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: AppErrorCode = thinking.isEmpty == false
            && doneReason?.isEmpty == false
            && doneReason?.caseInsensitiveCompare("length") != .orderedSame
            ? .provider(.thinkingWithoutFinalAnswer)
            : .provider(.emptyAssistantContent)

        var details: [String: String] = [
            "provider_error": providerError
        ]
        if let doneReason, doneReason.isEmpty == false {
            details["provider_done_reason"] = doneReason
        }
        if thinking.isEmpty == false {
            details["provider_has_thinking"] = "true"
        }

        return AppError(
            code: code,
            details: AppErrorDetails(details)
        )
    }

    func emptyAssistantContentPayload(
        response: OllamaChatResponse,
        providerError: String,
        extraDetails: [String: String]
    ) -> RealtimeErrorPayload {
        let appError = emptyAssistantContentError(
            response: response,
            providerError: providerError
        )
        guard appError.code == .provider(.emptyAssistantContent) else {
            return appError.realtimePayload(extraDetails: extraDetails)
        }

        var details = extraDetails
        details["app_error_code"] = appError.code.stableCode
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        return RealtimeErrorPayload(
            message: "Assistant returned empty content. Try increasing Max Response Tokens in Settings.",
            details: details
        )
    }
}

private extension OllamaLlmCapability {
    struct EmptyContentDiagnostics: Sendable {
        let rawLength: Int
        let trimmedLength: Int
        let containsAlphanumerics: Bool
        let scalarPreview: String
        let escapedPreview: String
    }

    func emptyContentDiagnostics(for content: String) -> EmptyContentDiagnostics {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = Array(content.unicodeScalars.prefix(12))
        let scalarPreview = scalars.isEmpty
            ? "<empty>"
            : scalars
                .map { String(format: "U+%04X", $0.value) }
                .joined(separator: ",")
        let escapedPreview = content.prefix(24).unicodeScalars.map { scalar in
            switch scalar {
            case "\n":
                return "\\n"
            case "\r":
                return "\\r"
            case "\t":
                return "\\t"
            default:
                if CharacterSet.controlCharacters.contains(scalar) {
                    return String(format: "\\u{%04X}", scalar.value)
                }
                return String(scalar)
            }
        }.joined()

        return EmptyContentDiagnostics(
            rawLength: content.count,
            trimmedLength: trimmed.count,
            containsAlphanumerics: content.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) },
            scalarPreview: scalarPreview,
            escapedPreview: escapedPreview.isEmpty ? "<empty>" : escapedPreview
        )
    }

    func textualToolCall(
        from content: String,
        enabledTools: [ToolDefinitionDTO]
    ) -> ProviderToolCallPayload? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, trimmed.first == "{", trimmed.last == "}" else {
            return nil
        }

        let root: JSONValue
        do {
            root = try JSONValue(data: Data(trimmed.utf8), decoder: JSONDecoder())
        } catch {
            return nil
        }

        guard case let .object(object) = root,
              case let .string(name)? = object["name"],
              case let .object(arguments)? = object["arguments"] else {
            return nil
        }

        let enabledNames = Set(enabledTools.lazy.filter(\.enabled).map(\.name))
        guard enabledNames.contains(name) else {
            return nil
        }

        return ProviderToolCallPayload(
            id: "ollama-text-tool-call-0",
            toolName: name,
            arguments: .object(arguments)
        )
    }
}

private extension OllamaLlmCapability {
    func toolCalls(from response: OllamaChatResponse) -> [ProviderToolCallPayload] {
        toolCalls(from: response, enabledTools: [])
    }
}

private extension OllamaLlmCapability {
    func cancel(taskFor responseID: UUID) async {
        if let eventTask = responseEventTasks[responseID] {
            eventTask.cancel()
        } else {
            pendingCancellations.insert(responseID)
        }
    }

    private func registerEventTask(_ task: Task<Void, Never>, for responseID: UUID) async -> EventTaskRegistration {
        if pendingCancellations.remove(responseID) != nil {
            return .cancelledBeforeStart
        }
        if responseEventTasks[responseID] != nil {
            return .duplicateInFlight
        }
        responseEventTasks[responseID] = task
        return .started
    }

    func clearEventTask(for responseID: UUID) {
        responseEventTasks.removeValue(forKey: responseID)
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }

    func makeCancelledEvent(
        conversationID: UUID,
        responseID: UUID
    ) -> ConversationResponseCancelledEvent {
        ConversationResponseCancelledEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: dateProvider()
        )
    }

    nonisolated func maxOutputTokens(from params: LLMParams?) -> Int {
        return (params ?? LLMParams()).sanitizedMaxOutputTokens(
            maxCap: ProviderDefaults.LLM.Ollama.maxOutputTokens
        )
    }

    nonisolated func temperature(from params: LLMParams?) -> Double {
        return (params ?? LLMParams()).sanitizedTemperature()
    }

    private static func makeChatOptions(
        numKeepTokens: Int?,
        maxOutputTokens: Int?,
        temperature: Double?
    ) -> ChatOptions? {
        if numKeepTokens == nil, maxOutputTokens == nil, temperature == nil {
            return nil
        }
        return ChatOptions(
            num_keep: numKeepTokens,
            num_predict: maxOutputTokens,
            temperature: temperature
        )
    }
}

private extension OllamaLlmCapability {
    static func makeRequest(
        baseURL: String,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 60,
        authKind: AuthKind,
        credentials: AuthCredentials?,
        keychain: KeychainClient
    ) -> URLRequest? {
        guard let url = resolveURL(baseURL: baseURL, path: path) else {
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        if let header = authorizationHeader(
            authKind: authKind,
            credentials: credentials ?? .none,
            keychain: keychain
        ) {
            request.addValue(header.value, forHTTPHeaderField: header.name)
        }
        return request
    }

    static func resolveURL(baseURL: String, path: String) -> URL? {
        guard var url = URL(string: baseURL) else { return nil }

        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard trimmedPath.isEmpty == false else { return url }

        let parts = trimmedPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathComponents = parts.first.map { $0.split(separator: "/").map(String.init) } ?? []

        for component in pathComponents where component.isEmpty == false {
            url.appendPathComponent(component)
        }

        guard parts.count == 2, let query = parts.last else {
            return url
        }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = String(query)
        return components?.url
    }

    static func authorizationHeader(
        authKind: AuthKind,
        credentials: AuthCredentials,
        keychain: KeychainClient
    ) -> HTTPHeader? {
        guard authKind == .bearer else { return nil }
        do {
            let resolved = try credentials.resolved(using: keychain)
            return resolved.authorizationHeader
        } catch {
            return nil
        }
    }

    static func cloudProviderBootstrapEnabledByBuildFlag() -> Bool {
        #if ENABLE_CLOUD_BOOTSTRAP
            return true
        #else
            return false
        #endif
    }
}

extension OllamaLlmCapability.NetworkClient {
    static func live(session: URLSession = .shared) -> Self {
        Self(
            data: { request in
                try await session.data(for: request)
            },
            stream: { request in
                let (bytes, response) = try await session.bytes(for: request)
                let stream = AsyncThrowingStream<Data, Error> { continuation in
                    let worker = Task<Void, Never> {
                        do {
                            for try await line in bytes.lines {
                                if Task.isCancelled { break }
                                guard line.isEmpty == false else { continue }
                                guard let data = line.data(using: .utf8) else { continue }
                                continuation.yield(data)
                            }
                            continuation.finish()
                        } catch is CancellationError {
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in
                        worker.cancel()
                    }
                }
                return (stream, response)
            }
        )
    }
}
