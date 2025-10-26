import Foundation
import Logging

private typealias MetadataValue = Logger.MetadataValue

private struct LegacyLlmLogMetadataContext: Sendable {
    let descriptor: ProviderDescriptor
    let conversationID: UUID?
    let responseID: UUID?

    init(
        descriptor: ProviderDescriptor,
        conversationID: UUID? = nil,
        responseID: UUID? = nil
    ) {
        self.descriptor = descriptor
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
        metadata["providerKind"] = .string(descriptor.kind.rawValue)
        metadata["connectionType"] = .string(descriptor.connectionType.rawValue)
        if descriptor.baseURL.isEmpty == false {
            metadata["baseURL"] = .string(descriptor.baseURL)
        }
        return metadata
    }
}

/// Bridges the existing `LLMProvider` API surface into the v2 `LlmCapability`
/// contract.
///
/// The realtime stack is still under construction, so HTTP-bound providers
/// continue to speak through `LLMProvider`. The adapter keeps those
/// implementations usable inside the new session pipeline until bespoke v2
/// capabilities land for every provider.
final actor LegacyLlmCapabilityAdapter: LlmCapability {
    private let descriptor: ProviderDescriptor
    private let provider: any LLMProvider
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Core.LegacyLlmCapabilityAdapter")

    private var continuation: AsyncStream<LlmSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var responseTasks: [UUID: Task<Void, Never>] = [:]
    private var conversationSequences: [UUID: Int] = [:]
    private var hasEmittedConnected = false
    private var pendingEvents: [LlmSessionEvent] = []

    init(
        descriptor: ProviderDescriptor,
        provider: any LLMProvider,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.descriptor = descriptor
        self.provider = provider
        self.eventBufferLimit = eventBufferLimit
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws {
        try await performCreateResponse(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try await performCancelResponse(cancellation)
    }

    nonisolated func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream(
            bufferingPolicy: .bufferingOldest(eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }

    nonisolated func teardown() async {
        await performTeardown()
    }
}

private extension LegacyLlmCapabilityAdapter {
    func performListModels(_ request: LlmModelListRequest) async throws {
        try Task.checkCancellation()
        let context = LegacyLlmLogMetadataContext(descriptor: descriptor)
        logger.debug(
            "Listing models",
            metadata: context.metadata()
        )
        let models = try await provider.listModels()
        logger.debug(
            "Models received",
            metadata: context.metadata([
                "modelCount": MetadataValue.stringConvertible(models.count)
            ])
        )
        let response = ServerBackedProviderModelListResponseEvent(
            requestID: request.requestID.uuidString,
            models: models.map { ServerBackedProviderModelListResponseEvent.Model(id: $0) }
        )
        emit(.providerModelListResponse(response))
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws {
        try Task.checkCancellation()
        let requestContext = LegacyLlmLogMetadataContext(
            descriptor: descriptor,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        guard responseTasks[request.responseID] == nil else {
            logger.warning(
                "Duplicate createResponse invocation",
                metadata: requestContext.metadata()
            )
            throw ProviderError.operationFailed("Response already in flight for \(request.responseID)")
        }

        logger.info(
            "Starting provider streaming completion",
            metadata: requestContext.metadata([
                "model": MetadataValue.string(request.modelID),
                "promptLength": MetadataValue.stringConvertible(request.prompt.count)
            ])
        )

        let stream = provider.startStreamingCompletion(
            model: request.modelID,
            promptParts: [request.prompt]
        )
        let descriptor = self.descriptor
        let dateProvider = self.dateProvider
        let uuidProvider = self.uuidProvider
        let task = Task<Void, Never> { [weak self, descriptor, dateProvider, uuidProvider, request, requestContext] in
            guard let self else { return }
            self.logger.debug(
                "Emitting responseCreated",
                metadata: requestContext.metadata()
            )
            await self.emit(
                .responseCreated(
                    ServerBackedLLMResponseCreatedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        createdAt: dateProvider(),
                        model: request.modelID
                    )
                )
            )

            var accumulated = ""
            var didComplete = false
            var tokenCount = 0

            do {
                responseLoop: for try await chunk in stream {
                    try Task.checkCancellation()
                    switch chunk {
                    case let .token(token):
                        accumulated.append(token.textChunk)
                        tokenCount += 1
                        self.logger.trace(
                            "Token received",
                            metadata: requestContext.metadata([
                                "tokenIndex": MetadataValue.stringConvertible(tokenCount),
                                "chunkLength": MetadataValue.stringConvertible(token.textChunk.count)
                            ])
                        )
                    case .done:
                        didComplete = true
                        self.logger.debug(
                            "Provider signalled completion",
                            metadata: requestContext.metadata([
                                "tokenCount": MetadataValue.stringConvertible(tokenCount)
                            ])
                        )
                        break responseLoop
                    }
                }

                guard didComplete else {
                    self.logger.warning(
                        "Provider stream finished without completion",
                        metadata: requestContext.metadata()
                    )
                    let error = ServerBackedErrorEvent(
                        message: "Provider stream ended without completion",
                        details: [
                            "providerKind": descriptor.kind.rawValue,
                            "connectionType": descriptor.connectionType.rawValue,
                            "tokenCount": "\(tokenCount)"
                        ]
                    )
                    await self.emit(.error(error))
                    return
                }

                self.logger.debug(
                    "Emitting responseCompleted",
                    metadata: requestContext.metadata([
                        "tokenCount": MetadataValue.stringConvertible(tokenCount),
                        "responseLength": MetadataValue.stringConvertible(accumulated.count)
                    ])
                )
                await self.emit(
                    .messageCreated(
                        ServerBackedLLMMessageCreatedEvent(
                            conversationID: request.conversationID,
                            messageID: uuidProvider(),
                            seq: self.nextSequence(for: request.conversationID),
                            role: .assistant,
                            text: accumulated,
                            createdAt: dateProvider(),
                            updatedAt: dateProvider(),
                            isDeleted: false
                        )
                    )
                )
                await self.emit(
                    .responseCompleted(
                        ServerBackedLLMResponseCompletedEvent(
                            conversationID: request.conversationID,
                            responseID: request.responseID,
                            updatedAt: dateProvider()
                        )
                    )
                )
            } catch is CancellationError {
                self.logger.debug(
                    "Response streaming cancelled",
                    metadata: requestContext.metadata()
                )
            } catch {
                self.logger.error(
                    "Provider stream failed",
                    metadata: requestContext.metadata([
                        "error": MetadataValue(stringLiteral: String(describing: error))
                    ])
                )
                let failure = ServerBackedLLMResponseFailedEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    error: ServerBackedErrorEvent(
                        message: "Provider stream failed",
                        details: [
                            "providerKind": descriptor.kind.rawValue,
                            "connectionType": descriptor.connectionType.rawValue,
                            "error": String(describing: error)
                        ]
                    )
                )
                await self.emit(.responseFailed(failure))
            }
        }

        responseTasks[request.responseID] = task
    }

    func performCancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()
        let context = LegacyLlmLogMetadataContext(
            descriptor: descriptor,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID
        )
        guard let task = responseTasks.removeValue(forKey: cancellation.responseID) else {
            logger.warning(
                "Cancel requested for non-existent response",
                metadata: context.metadata()
            )
            return
        }
        logger.debug(
            "Cancelling provider response stream",
            metadata: context.metadata()
        )
        task.cancel()
        await emit(
            .responseCancelled(
                ServerBackedLLMResponseCancelledEvent(
                    conversationID: cancellation.conversationID,
                    responseID: cancellation.responseID,
                    updatedAt: dateProvider()
                )
            )
        )
    }

    func performTeardown() async {
        responseTasks.values.forEach { $0.cancel() }
        responseTasks.removeAll()
        await emit(.disconnected(ServerBackedSessionDisconnection()))
    }

    func install(continuation: AsyncStream<LlmSessionEvent>.Continuation) async {
        try? await Task.sleep(for: .milliseconds(50))
        if let existingIdentifier = continuationIdentifier,
           ObjectIdentifier(continuation) != existingIdentifier {
            logger.error(
                "Legacy LLM adapter supports only a single subscriber"
            )
            continuation.finish()
            return
        }

        if let previous = self.continuation {
            previous.finish()
        }

        continuationIdentifier = ObjectIdentifier(continuation)
        self.continuation = continuation

        for pending in pendingEvents {
            continuation.yield(pending)
        }
        pendingEvents.removeAll()

        if hasEmittedConnected == false {
            hasEmittedConnected = true
            continuation.yield(.connected)
        }
    }

    func emit(_ event: LlmSessionEvent) {
        if let continuation {
            continuation.yield(event)
        } else {
            pendingEvents.append(event)
            if pendingEvents.count > eventBufferLimit {
                pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
            }
        }
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0]
        conversationSequences[conversationID] = next + 1
        return next
    }
}
