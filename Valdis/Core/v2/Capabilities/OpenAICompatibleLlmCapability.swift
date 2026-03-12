import Foundation
import Logging
import OpenAI

/// Stateless LLM capability for OpenAI-compatible HTTP providers (OpenAI, OpenRouter, etc.).
///
/// Uses Chat Completions (`/chat/completions`) with message history and supports relaxed parsing
/// for non-OpenAI hosts.
final actor OpenAICompatibleLlmCapability: ToolLoopContinuingLlmCapability {
    private enum EventTaskRegistration {
        case started
        case cancelledBeforeStart
        case duplicateInFlight
    }

    struct LogMetadataContext: Sendable {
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

    let snapshot: ProviderSnapshot
    let keychain: KeychainClient
    let dateProvider: @Sendable () -> Date
    let uuidProvider: @Sendable () -> UUID
    let logger = Logger(label: "Capabilities.OpenAICompatibleLlmCapability")
    let promptBuilder = OpenAIPromptBuilder()
    let attachmentBinaryResolver: AttachmentBinaryResolver
    let attachmentPayloadEncoders: AttachmentPayloadEncoders

    var conversationSequences: [UUID: Int] = [:]
    var responseTasks: [UUID: Task<LlmResponseResult, Never>] = [:]
    var responseEventTasks: [UUID: Task<Void, Never>] = [:]
    var pendingCancellations: Set<UUID> = []
    var modelSupportCache: [String: LlmModelSupportSnapshot] = [:]

    init(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient = .live,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults
    ) {
        self.snapshot = snapshot
        self.keychain = keychain
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentPayloadEncoders = attachmentPayloadEncoders
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await performCreateResponse(request)
    }

    nonisolated func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try await performCreateResponseEvents(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }
}

extension OpenAICompatibleLlmCapability {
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
        let imageDataURLsByAttachmentID = try await self.imageDataURLsByAttachmentID(
            for: promptEnvelope.history,
            requestContext: requestContext
        )
        var messages = promptBuilder.makeMessages(
            envelope: promptEnvelope,
            imageDataURLsByAttachmentID: imageDataURLsByAttachmentID
        )
        for round in rounds {
            messages.append(
                .assistant(
                    .init(
                        content: round.leadingText?.isEmpty == false ? .textContent(round.leadingText!) : nil,
                        toolCalls: try round.toolCalls.map { toolCall in
                            .init(
                                id: toolCall.id,
                                function: .init(
                                    arguments: try ToolExecutionOutputEncoder.string(from: toolCall.arguments),
                                    name: toolCall.toolName
                                )
                            )
                        }
                    )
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
        let result = try await fetchChatResult(
            request: request,
            messages: messages,
            logger: logger
        )
        let providerEvents = try await providerStepResults(
            from: result,
            request: request,
            errorDetails: errorDetails,
            logger: logger
        )
        let builder = LlmResponseEventStreamBuilder(
            dateProvider: dateProvider,
            uuidProvider: uuidProvider,
            nextSequence: nextSequence,
            providerStepProvider: { _, _ in providerEvents },
            errorPayloadProvider: { error in
                LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
            }
        )
        return builder.streamResponseEvents(request: request, promptEnvelope: promptEnvelope)
    }

    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()

        let kind = snapshot.params.openAICompatibleKind?.lowercased() ?? ""
        return try await listModels(for: kind)
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try Task.checkCancellation()
        let promptEnvelope = request.promptEnvelope
        let supportSnapshot = modelSupportCache[request.modelID] ?? .unknown
        let imageAttachmentCount = request.history.reduce(0) { partialResult, message in
            partialResult + message.attachmentIDs.count
        }

        var startMetadata: Logger.Metadata = [
            "model": Logger.MetadataValue.string(request.modelID),
            "historyCount": Logger.MetadataValue.stringConvertible(request.history.count),
            "modelSupportImage": Logger.MetadataValue.string(supportSnapshot.image.rawValue)
        ]
        if imageAttachmentCount > 0 {
            startMetadata["imageAttachmentCount"] = Logger.MetadataValue.stringConvertible(imageAttachmentCount)
        }
        if let promptEnvelope {
            startMetadata["systemPromptCount"] = Logger.MetadataValue.stringConvertible(promptEnvelope.systemPrompts.count)
            startMetadata["historyCount"] = Logger.MetadataValue.stringConvertible(promptEnvelope.history.count)
            if let numKeep = promptEnvelope.numKeepTokens {
                startMetadata["numKeepTokens"] = Logger.MetadataValue.stringConvertible(numKeep)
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

            let providerStepProvider: LlmResponseEventStreamBuilder.ProviderStepProvider = { request, promptEnvelope in
                let result = try await self.fetchChatResult(
                    request: request,
                    promptEnvelope: promptEnvelope,
                    promptBuilder: promptBuilder,
                    logger: logger
                )
                return try await self.providerStepResults(
                    from: result,
                    request: request,
                    errorDetails: errorDetails,
                    logger: logger
                )
            }

            let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
                LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
            }

            let builder = LlmResponseEventStreamBuilder(
                dateProvider: dateProvider,
                uuidProvider: uuidProvider,
                nextSequence: nextSequence,
                providerStepProvider: providerStepProvider,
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

    func performCreateResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try Task.checkCancellation()
        guard let promptEnvelope = request.promptEnvelope else {
            throw ProviderError.operationFailed("Prompt envelope missing")
        }
        let supportSnapshot = modelSupportCache[request.modelID] ?? .unknown
        let imageAttachmentCount = request.history.reduce(0) { partialResult, message in
            partialResult + message.attachmentIDs.count
        }

        var startMetadata: Logger.Metadata = [
            "model": Logger.MetadataValue.string(request.modelID),
            "historyCount": Logger.MetadataValue.stringConvertible(request.history.count),
            "modelSupportImage": Logger.MetadataValue.string(supportSnapshot.image.rawValue)
        ]
        if imageAttachmentCount > 0 {
            startMetadata["imageAttachmentCount"] = Logger.MetadataValue.stringConvertible(imageAttachmentCount)
        }
        startMetadata["systemPromptCount"] = Logger.MetadataValue.stringConvertible(promptEnvelope.systemPrompts.count)
        startMetadata["historyCount"] = Logger.MetadataValue.stringConvertible(promptEnvelope.history.count)
        if let numKeep = promptEnvelope.numKeepTokens {
            startMetadata["numKeepTokens"] = Logger.MetadataValue.stringConvertible(numKeep)
        }
        logger.info(
            "Starting completion",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata(startMetadata)
        )

        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let nextSequence: @Sendable (UUID) async -> Int = { [self] conversationID in
            await self.nextSequence(for: conversationID)
        }
        let providerStepProvider: LlmResponseEventStreamBuilder.ProviderStepProvider = { request, promptEnvelope in
            let result = try await self.fetchChatResult(
                request: request,
                promptEnvelope: promptEnvelope,
                promptBuilder: self.promptBuilder,
                logger: self.logger
            )
            return try await self.providerStepResults(
                from: result,
                request: request,
                errorDetails: errorDetails,
                logger: self.logger
            )
        }
        let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
            LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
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
                    nextSequence: nextSequence,
                    providerStepProvider: providerStepProvider,
                    errorPayloadProvider: streamErrorPayloadProvider
                )
                let built = builder.streamResponseEvents(
                    request: request,
                    promptEnvelope: promptEnvelope
                )
                for await event in built {
                    continuation.yield(event)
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
                    let payload = RealtimeErrorPayload(
                        message: AppError.from(
                            ProviderError.operationFailed("Response already in flight for \(request.responseID)")
                        ).userFacingMessage,
                        details: [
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

    func fetchChatResult(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        promptBuilder: OpenAIPromptBuilder,
        logger: Logger
    ) async throws -> ChatResult {
        try Task.checkCancellation()
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        let imageDataURLsByAttachmentID: [UUID: String]
        do {
            imageDataURLsByAttachmentID = try await self.imageDataURLsByAttachmentID(
                for: promptEnvelope.history,
                requestContext: requestContext
            )
        } catch {
            logger.error(
                "Image payload assembly failed",
                metadata: requestContext.metadata([
                    "error": .string(error.localizedDescription)
                ])
            )
            throw error
        }
        let messages = promptBuilder.makeMessages(
            envelope: promptEnvelope,
            imageDataURLsByAttachmentID: imageDataURLsByAttachmentID
        )
        return try await fetchChatResult(
            request: request,
            messages: messages,
            logger: logger
        )
    }

    func fetchChatResult(
        request: LlmInferenceRequest,
        messages: [ChatQuery.ChatCompletionMessageParam],
        logger: Logger
    ) async throws -> ChatResult {
        try Task.checkCancellation()
        guard messages.isEmpty == false else {
            throw ProviderError.operationFailed("Empty chat payload")
        }

        let kind = snapshot.params.openAICompatibleKind?.lowercased() ?? ""
        let client = try makeClient()
        let maxOutputTokens = maxOutputTokens(from: request.params)
        let temperature = temperature(from: request.params)
        let query = makeChatQuery(
            kind: kind,
            request: request,
            supportSnapshot: modelSupportCache[request.modelID] ?? .unknown,
            messages: messages,
            maxOutputTokens: maxOutputTokens,
            temperature: temperature
        )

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

        return result
    }

    func toolCalls(from result: ChatResult) throws -> [ProviderToolCallPayload] {
        guard let toolCalls = result.choices.first?.message.toolCalls else {
            return []
        }

        return try toolCalls.map { toolCall in
            ProviderToolCallPayload(
                id: toolCall.id,
                toolName: toolCall.function.name,
                arguments: try ProviderToolCallParser.decodeArguments(
                    toolCall.function.arguments,
                    provider: "openai_compatible",
                    toolName: toolCall.function.name,
                    toolCallID: toolCall.id
                )
            )
        }
    }

    func providerStepResults(
        from result: ChatResult,
        request: LlmInferenceRequest,
        errorDetails: [String: String],
        logger: Logger
    ) async throws -> AsyncStream<LlmResponseEventStreamBuilder.ProviderStepResult> {
        let answer = result.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedToolCalls = try toolCalls(from: result)

        logger.info(
            "Completion finished",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata([
                "tokenCount": Logger.MetadataValue.stringConvertible(result.usage?.totalTokens ?? 0),
                "toolCallCount": Logger.MetadataValue.stringConvertible(parsedToolCalls.count)
            ])
        )

        if parsedToolCalls.isEmpty == false {
            return ProviderToolCallEventBridge.stream(
                leadingText: answer,
                toolCalls: parsedToolCalls,
                uuidProvider: uuidProvider,
                failurePayload: ProviderToolCallEventBridge.unavailableFailurePayload(
                    provider: "openai_compatible",
                    toolCalls: parsedToolCalls,
                    fallbackDetails: errorDetails
                )
            )
        }

        guard answer.isEmpty == false else {
            throw ProviderError.operationFailed("Assistant returned empty content. Try increasing Max Response Tokens in Settings.")
        }

        return AsyncStream { continuation in
            continuation.yield(.completed(.init(text: answer)))
            continuation.finish()
        }
    }

    private func imageDataURLsByAttachmentID(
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
            config: .openAICompatible
        )
        logger.info(
            "Image binaries encoded",
            metadata: requestContext.metadata([
                "encodedImageCount": .stringConvertible(encoded.count),
                "encodedMimeSummary": .string(encodedMimeSummary(encoded))
            ])
        )

        var urlsByID: [UUID: String] = [:]
        urlsByID.reserveCapacity(encoded.count)
        for payload in encoded {
            urlsByID[payload.id] = "data:\(payload.mimeType);base64,\(payload.bytes.base64EncodedString())"
        }
        logger.info(
            "OpenAI image parts prepared",
            metadata: requestContext.metadata([
                "imagePartCount": .stringConvertible(urlsByID.count)
            ])
        )
        return urlsByID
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

    func cancel(taskFor responseID: UUID) async {
        if let task = responseTasks[responseID] {
            task.cancel()
            responseEventTasks[responseID]?.cancel()
        } else {
            if let eventTask = responseEventTasks[responseID] {
                eventTask.cancel()
            } else {
                pendingCancellations.insert(responseID)
            }
        }
    }

    private func registerEventTask(_ task: Task<Void, Never>, for responseID: UUID) async -> EventTaskRegistration {
        if pendingCancellations.remove(responseID) != nil {
            return .cancelledBeforeStart
        }
        if responseTasks[responseID] != nil || responseEventTasks[responseID] != nil {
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
}

extension OpenAICompatibleLlmCapability {
    func effectiveBaseURL(for kind: String) -> String {
        let resolved = snapshot.baseURL.nonEmpty
            ?? ProviderDefaults.LLM.OpenAICompatible.baseURL(for: kind.nonEmpty ?? "openai")
        switch kind.lowercased() {
        case "lmstudio":
            return lmStudioOpenAIBaseURL(from: resolved)
        default:
            return resolved
        }
    }

    func makeClient() throws -> OpenAI {
        guard let kindRaw = snapshot.params.openAICompatibleKind?.lowercased(),
              kindRaw.isEmpty == false else {
            throw ProviderError.operationFailed("Missing OpenAI-compatible provider kind")
        }
        let baseURL = effectiveBaseURL(for: kindRaw)
        guard let components = URLComponents(string: baseURL), let host = components.host else {
            throw URLError(.badURL)
        }
        let scheme = components.scheme ?? "https"
        let port = components.port ?? (scheme == "http" ? 80 : 443)
        let token = try resolvedToken(for: kindRaw)
        let basePath = URLComponents(string: baseURL)?.path.nonEmpty ?? "/"

        var headers: [String: String] = [:]
        headers["HTTP-Referer"] = AppEnvironment.shared.siteURL.absoluteString
        headers["X-Title"] = AppEnvironment.shared.appName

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
        let middlewares = middlewares(for: kindRaw)
        return OpenAI(configuration: configuration, middlewares: middlewares)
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
        return (params ?? LLMParams()).sanitizedMaxOutputTokens(
            maxCap: ProviderDefaults.LLM.OpenAICompatible.maxOutputTokens
        )
    }

    nonisolated func temperature(from params: LLMParams?) -> Double {
        return (params ?? LLMParams()).sanitizedTemperature()
    }

    nonisolated static func parsingOptions(for kind: String) -> ParsingOptions {
        kind.lowercased() == "openai" ? [] : .relaxed
    }

    func resolvedToken(for kind: String) throws -> String? {
        let resolvedAuth = try snapshot.authCredentials.resolved(using: keychain)
        if case let .bearer(token) = resolvedAuth {
            return token
        }
        if kind.lowercased() == "lmstudio" {
            return nil
        }
        throw ProviderError.operationFailed("Missing API key")
    }
}

extension OpenAICompatibleLlmCapability {
    func requiredToken(for kind: String) throws -> String {
        guard let token = try resolvedToken(for: kind) else {
            throw ProviderError.operationFailed("Missing API key")
        }
        return token
    }
}

extension DecodingError {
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

extension Array where Element == CodingKey {
    var codingPathDescription: String {
        guard isEmpty == false else { return "<root>" }
        return map { $0.stringValue }.joined(separator: ".")
    }
}

extension Data {
    var safeString: String {
        let text = String(data: self, encoding: .utf8) ?? "<non-utf8>"
        let maxLength = 2048
        if text.count <= maxLength { return text }
        let prefix = text.prefix(maxLength)
        return "\(prefix)…"
    }
}

// MARK: - Prompt builder

struct OpenAIPromptBuilder: LlmPromptBuilder {
    func makeMessages(envelope: PromptEnvelope) -> [ChatQuery.ChatCompletionMessageParam] {
        makeMessages(envelope: envelope, imageDataURLsByAttachmentID: [:])
    }

    func makeMessages(
        envelope: PromptEnvelope,
        imageDataURLsByAttachmentID: [UUID: String]
    ) -> [ChatQuery.ChatCompletionMessageParam] {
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
                let trimmed = chunk.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let imageParts = chunk.attachmentIDs.compactMap { attachmentID in
                    imageDataURLsByAttachmentID[attachmentID]
                }
                if imageParts.isEmpty {
                    guard trimmed.isEmpty == false else { continue }
                    messages.append(
                        .user(
                            .init(
                                content: .string(trimmed)
                            )
                        )
                    )
                } else {
                    var parts: [ChatQuery.ChatCompletionMessageParam.UserMessageParam.Content.ContentPart] = []
                    if trimmed.isEmpty == false {
                        parts.append(.text(.init(text: trimmed)))
                    }
                    for url in imageParts {
                        parts.append(
                            .image(
                                .init(
                                    imageUrl: .init(
                                        url: url,
                                        detail: nil
                                    )
                                )
                            )
                        )
                    }
                    guard parts.isEmpty == false else { continue }
                    messages.append(
                        .user(
                            .init(
                                content: .contentParts(parts)
                            )
                        )
                    )
                }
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
