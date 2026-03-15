import Foundation
import Logging

private struct ServerBackedLlmListModelsCounter: Sendable {
    private actor Storage {
        var value: Int = 0

        func increment() -> Int {
            value += 1
            return value
        }
    }

    static let shared = ServerBackedLlmListModelsCounter()

    private let storage = Storage()
    private let logger = Logger(label: "ServerBackedListModelsCounter")

    func increment() async {
        let newValue = await storage.increment()
        logger.info(
            "server_backed_llm_list_models_incremented",
            metadata: ["count": .stringConvertible(newValue)]
        )
    }
}

private typealias MetadataValue = Logger.MetadataValue

final actor ServerBackedLlmCapability: LlmCapability {
    private struct ResponseContext: Sendable {
        var requestID: UUID
        var conversationID: UUID
        var message: ConversationItemAddedEvent?
    }

    private struct LogMetadataContext: Sendable {
        let snapshot: ProviderSnapshot
        let conversationID: UUID?
        let responseID: UUID?
        let commandID: UUID?

        init(
            snapshot: ProviderSnapshot,
            conversationID: UUID? = nil,
            responseID: UUID? = nil,
            commandID: UUID? = nil
        ) {
            self.snapshot = snapshot
            self.conversationID = conversationID
            self.responseID = responseID
            self.commandID = commandID
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            if let conversationID {
                metadata["conversationId"] = .string(conversationID.uuidString)
            }
            if let responseID {
                metadata["responseId"] = .string(responseID.uuidString)
            }
            if let commandID {
                metadata["commandId"] = .string(commandID.uuidString)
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
    private let transport: any TransportConnection
    private let policy: SessionPolicy
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger
    private let provisioning: ModelProvisioning?
    private let conversationsFacetRef: LlmConversationsFacet?

    private var responseCommands: [UUID: UUID] = [:]
    private var modelContinuations: [UUID: CheckedContinuation<[LlmModel], Error>] = [:]
    private var modelErrors: [UUID: String?] = [:]
    private var responseContinuations: [UUID: AsyncStream<InferenceEvent>.Continuation] = [:]
    private var responseContexts: [UUID: ResponseContext] = [:]
    private var responseByConversation: [UUID: UUID] = [:]
    
    init(
        snapshot: ProviderSnapshot,
        transport: any TransportConnection,
        conversationsClient: ConversationsClient,
        policy: SessionPolicy = SessionPolicy(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.ServerBackedLlmCapability")
    ) throws {
        self.snapshot = snapshot
        self.policy = policy
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger
        self.transport = transport

        provisioning = nil
        conversationsFacetRef = ServerBackedConversationsFacet(
            snapshot: snapshot,
            transport: transport,
            conversations: conversationsClient,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider,
            logger: logger
        )

        Task { [weak self] in
            await self?.startEventLoop()
        }
    }

    nonisolated var modelProvisioning: ModelProvisioning? { provisioning }
    nonisolated var conversationsFacet: LlmConversationsFacet? { conversationsFacetRef }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try await performCreateResponseEvents(request)
    }

    nonisolated func resumeResponseEvents(_ request: LlmResponseResumeRequest) async throws -> AsyncStream<InferenceEvent> {
        try await performResumeResponseEvents(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try await performCancelResponse(cancellation)
    }

    func modelListError(for requestID: UUID) async -> String? {
        modelErrors.removeValue(forKey: requestID) ?? nil
    }

}

private extension ServerBackedLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()

        if modelContinuations[request.requestID] != nil {
            throw ProviderError.operationFailed("Model list already pending for \(request.requestID)")
        }

        let context = LogMetadataContext(snapshot: snapshot, commandID: request.requestID)
        let logger = self.logger
        let requestID = request.requestID

        await ServerBackedLlmListModelsCounter.shared.increment()

        let waitForResponse: @Sendable () async throws -> [LlmModel] = {
            try await withCheckedThrowingContinuation { continuation in
                Task { [request, context] in
                    await self.storeModelContinuation(id: request.requestID, continuation: continuation)
                    await self.dispatchModelList(request: request, context: context)
                }
            }
        }

        if policy.requestTimeout > .zero {
            return try await withThrowingTaskGroup(of: [LlmModel].self) { group in
                defer { group.cancelAll() }

                group.addTask {
                    try await waitForResponse()
                }

                group.addTask { [policy, requestID, logger] in
                    try await Task.sleep(for: policy.requestTimeout)
                    logger.warning(
                        "server_backed_tags_timeout",
                        metadata: [
                            "requestId": .string(requestID.uuidString),
                            "timeoutSeconds": .stringConvertible(policy.requestTimeout.components.seconds)
                        ]
                    )
                    await self.failModelRequest(
                        id: requestID,
                        error: ProviderError.operationFailed("Model list timed out")
                    )
                    throw ProviderError.operationFailed("Model list timed out")
                }

                guard let result = try await group.next() else {
                    throw ProviderError.cancelled
                }

                return result
            }
        }

        return try await waitForResponse()
    }

    func performCreateResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try Task.checkCancellation()

        let context = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID,
            commandID: request.requestID
        )

        guard responseContinuations[request.responseID] == nil else {
            logger.warning(
                "Duplicate response creation requested",
                metadata: context.metadata()
            )
            throw ProviderError.operationFailed("Response already pending for \(request.responseID)")
        }

        responseCommands[request.responseID] = request.requestID
        responseContexts[request.responseID] = ResponseContext(
            requestID: request.requestID,
            conversationID: request.conversationID
        )
        responseByConversation[request.conversationID] = request.responseID

        return AsyncStream { continuation in
            responseContinuations[request.responseID] = continuation

            continuation.onTermination = { _ in
                Task<Void, Never> {
                    await self.handleStreamTermination(responseID: request.responseID)
                }
            }

            Task<Void, Never> {
                await self.dispatchCreateResponse(request: request, context: context)
            }
        }
    }

    func performResumeResponseEvents(_ request: LlmResponseResumeRequest) async throws -> AsyncStream<InferenceEvent> {
        try Task.checkCancellation()

        let context = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID,
            commandID: request.requestID
        )

        guard responseContinuations[request.responseID] == nil else {
            logger.warning(
                "Duplicate response resume requested",
                metadata: context.metadata()
            )
            throw ProviderError.operationFailed("Response already pending for \(request.responseID)")
        }

        responseCommands[request.responseID] = request.requestID
        responseContexts[request.responseID] = ResponseContext(
            requestID: request.requestID,
            conversationID: request.conversationID
        )
        responseByConversation[request.conversationID] = request.responseID

        return AsyncStream { continuation in
            responseContinuations[request.responseID] = continuation

            continuation.onTermination = { _ in
                Task<Void, Never> {
                    await self.handleStreamTermination(responseID: request.responseID)
                }
            }

            Task<Void, Never> {
                await self.dispatchResumeResponse(request: request, context: context)
            }
        }
    }

    func performCancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try Task.checkCancellation()

        let cancellationCommandID = uuidProvider()
        let context = LogMetadataContext(
            snapshot: snapshot,
            conversationID: cancellation.conversationID,
            responseID: cancellation.responseID,
            commandID: cancellationCommandID
        )

        if let trackedCommandID = responseCommands.removeValue(forKey: cancellation.responseID) {
            transport.cancel(id: .command(trackedCommandID))
            await Task.yield()
        } else {
            logger.warning(
                "Attempted to cancel unknown response",
                metadata: context.metadata()
            )
        }

        let cancelEvent = ConversationResponseCancelRequestEvent(
            conversation_id: cancellation.conversationID
        )
        try await sendCommand(
            id: cancellationCommandID,
            event: cancelEvent,
            context: context
        )
        logger.debug(
            "Response cancellation dispatched",
            metadata: context.metadata()
        )
    }
}

private extension ServerBackedLlmCapability {
    func startEventLoop() async {
        let events = transport.events()
        for await event in events {
            await handle(sessionEvent: event)
        }
        await failAll(error: ProviderError.operationFailed("Session disconnected"))
    }

    private func dispatchModelList(
        request: LlmModelListRequest,
        context: LogMetadataContext
    ) async {
        do {
            let envelope = ProviderTagsRequestEvent(request_id: request.requestID.uuidString)
            logger.info(
                "server_backed_tags_request_dispatched",
                metadata: context.metadata(["requestId": .string(request.requestID.uuidString)])
            )
            try await sendCommand(id: request.requestID, event: envelope, context: context)
        } catch {
            await failModelRequest(id: request.requestID, error: error)
        }
    }

    private func dispatchCreateResponse(
        request: LlmInferenceRequest,
        context: LogMetadataContext
    ) async {
        do {
            try await sendResumeResponse(
                request: LlmResponseResumeRequest(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    requestID: request.requestID,
                    replyToMessageID: request.replyToMessageID,
                    modelID: request.modelID,
                    params: request.params,
                    promptMode: request.promptMode,
                    languageCode: request.languageCode,
                    voiceGenderHint: request.voiceGenderHint,
                    globalSystemPrompt: request.globalSystemPrompt
                ),
                context: context
            )
        } catch {
            await failResponse(
                responseID: request.responseID,
                error: error,
                context: context
            )
        }
    }

    private func dispatchResumeResponse(
        request: LlmResponseResumeRequest,
        context: LogMetadataContext
    ) async {
        do {
            try await sendResumeResponse(request: request, context: context)
        } catch {
            await failResponse(
                responseID: request.responseID,
                error: error,
                context: context
            )
        }
    }

    private func sendResumeResponse(
        request: LlmResponseResumeRequest,
        context: LogMetadataContext
    ) async throws {
        let responseEvent = ConversationResponseCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            reply_to: request.replyToMessageID,
            response_id: request.responseID,
            model: request.modelID.nonEmpty,
            params: request.params,
            prompt_mode: request.promptMode,
            language_code: request.languageCode,
            voice_gender_hint: request.voiceGenderHint,
            global_system_prompt: request.globalSystemPrompt
        )

        try await sendCommand(
            id: request.requestID,
            event: responseEvent,
            context: context
        )
    }

    func handle(sessionEvent: RealtimeSessionEvent) async {
        let mapped = LlmSessionEvent(sessionEvent: sessionEvent)

        switch mapped {
        case .connected:
            break

        case .disconnected(let disconnection):
            let trimmed = disconnection.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = (trimmed?.isEmpty == false)
                ? "Provider disconnected: \(trimmed ?? "")"
                : "Provider disconnected"
            await failAll(error: ProviderError.operationFailed(reason))

        case let .providerTagsResponse(response):
            guard let requestID = UUID(uuidString: response.requestID) else { return }
            modelErrors[requestID] = response.warningMessage
            logger.info(
                "server_backed_tags_response_received",
                metadata: [
                    "requestId": .string(requestID.uuidString),
                    "modelCount": .stringConvertible(response.models.count),
                    "warning": .string(response.warningMessage ?? "")
                ]
            )
            if let continuation = modelContinuations.removeValue(forKey: requestID) {
                let models = response.models.map { LlmModel(id: $0.id) }
                continuation.resume(returning: models)
            } else {
                logger.warning(
                    "server_backed_tags_response_untracked",
                    metadata: ["requestId": .string(requestID.uuidString)]
                )
            }

        case .conversationListResponse:
            break

        case let .conversationItemAdded(event):
            guard event.role == .assistant else { return }
            guard let responseID = responseByConversation[event.conversationID],
                  var context = responseContexts[responseID] else { return }
            context.message = event
            responseContexts[responseID] = context

        case let .conversationItemUpdated(event):
            guard event.role == .assistant else { return }
            guard let responseID = responseByConversation[event.conversationID],
                  var context = responseContexts[responseID] else { return }
            let updated = ConversationItemAddedEvent(
                conversationID: event.conversation_id,
                messageID: event.message.id,
                seq: event.message.seq,
                role: event.message.role,
                text: event.message.text,
                createdAt: event.message.created_at,
                updatedAt: event.message.updated_at,
                isDeleted: event.message.is_deleted
            )
            context.message = updated
            responseContexts[responseID] = context

        case let .responseCompleted(completion):
            finishResponse(responseID: completion.responseID) { context in
                let message = context?.message
                guard let message else {
                    throw ProviderError.operationFailed("Assistant response missing for \(completion.responseID)")
                }
                return .completed(message: message, completion: completion)
            }

        case let .responseFailed(payload):
            finishResponse(responseID: payload.responseID) { _ in
                .failed(payload)
            }

        case let .responseCancelled(payload):
            finishResponse(responseID: payload.responseID) { _ in
                .cancelled(payload)
            }

        case let .error(errorPayload):
            await failAll(error: ProviderError.operationFailed(errorPayload.message))

        case .conversationCreated,
             .conversationUpdated,
             .conversationDeleted,
             .responseCreated,
             .toolsSkipped,
             .unknown:
            break
        }
    }

    private func sendCommand<Event: RealtimeEvent>(
        id: UUID,
        event: Event,
        context: LogMetadataContext
    ) async throws {
        let commandKind = Swift.type(of: event).eventType.rawValue

        let envelope: RealtimeEventEnvelope
        do {
            envelope = try RealtimeEventEnvelope(event)
        } catch {
            logger.error(
                "Failed to encode realtime command",
                metadata: context.metadata([
                    "commandKind": .string(commandKind),
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }

        let command = TransportCommand(id: id, payload: .realtime(envelope))
        do {
            try await transport.send(command)
        } catch {
            logger.error(
                "Failed to dispatch server-backed command",
                metadata: context.metadata([
                    "commandKind": .string(commandKind),
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }

    private func storeModelContinuation(
        id: UUID,
        continuation: CheckedContinuation<[LlmModel], Error>
    ) {
        modelContinuations[id] = continuation
    }

    func failModelRequest(id: UUID, error: Error) async {
        logger.warning(
            "server_backed_tags_failed",
            metadata: [
                "requestId": .string(id.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        guard let continuation = modelContinuations.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func failResponse(
        responseID: UUID,
        error: Error,
        context: LogMetadataContext
    ) async {
        responseCommands.removeValue(forKey: responseID)
        let responseContext = removeContext(for: responseID)

        guard let continuation = responseContinuations.removeValue(forKey: responseID) else { return }

        logger.error(
            "Response failed to dispatch",
            metadata: context.metadata([
                "error": .string(String(describing: error))
            ])
        )

        let conversationID = responseContext?.conversationID ?? context.conversationID ?? uuidProvider()
        continuation.yield(
            .failed(
                ConversationResponseFailedEvent(
                    conversationID: conversationID,
                    responseID: responseID,
                    error: failurePayload(for: error),
                    updatedAt: dateProvider()
                )
            )
        )
        continuation.finish()
    }

    private func finishResponse(
        responseID: UUID,
        buildEvent: (ResponseContext?) throws -> InferenceEvent
    ) {
        responseCommands.removeValue(forKey: responseID)
        let context = removeContext(for: responseID)

        guard let continuation = responseContinuations.removeValue(forKey: responseID) else { return }

        do {
            let event = try buildEvent(context)
            continuation.yield(event)
        } catch {
            let conversationID = context?.conversationID ?? uuidProvider()
            continuation.yield(
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: failurePayload(for: error),
                        updatedAt: dateProvider()
                    )
                )
            )
        }
        continuation.finish()
    }

    @discardableResult
    private func removeContext(for responseID: UUID) -> ResponseContext? {
        guard let context = responseContexts.removeValue(forKey: responseID) else { return nil }
        let conversationID = context.conversationID
        if responseByConversation[conversationID] == responseID {
            responseByConversation.removeValue(forKey: conversationID)
        }
        return context
    }

    private func handleStreamTermination(responseID: UUID) async {
        let continuation = responseContinuations.removeValue(forKey: responseID)
        let responseContext = removeContext(for: responseID)
        let trackedCommandID = responseCommands.removeValue(forKey: responseID)

        guard continuation != nil || responseContext != nil || trackedCommandID != nil else {
            return
        }

        guard let responseContext else {
            if let trackedCommandID {
                transport.cancel(id: .command(trackedCommandID))
            }
            return
        }

        let cancellationCommandID = uuidProvider()
        let context = LogMetadataContext(
            snapshot: snapshot,
            conversationID: responseContext.conversationID,
            responseID: responseID,
            commandID: cancellationCommandID
        )

        if let trackedCommandID {
            transport.cancel(id: .command(trackedCommandID))
            await Task.yield()
        }

        do {
            let cancelEvent = ConversationResponseCancelRequestEvent(
                conversation_id: responseContext.conversationID
            )
            try await sendCommand(
                id: cancellationCommandID,
                event: cancelEvent,
                context: context
            )
            logger.debug(
                "Response cancelled after stream termination",
                metadata: context.metadata()
            )
        } catch {
            logger.error(
                "Failed to cancel response after stream termination",
                metadata: context.metadata([
                    "error": .string(String(describing: error))
                ])
            )
        }
    }

    private func failurePayload(for error: Error) -> RealtimeErrorPayload {
        let appError = AppError.from(error)
        var details: [String: String] = [
            "error_type": ConversationErrorType(from: error).rawValue,
            "app_error_code": appError.code.stableCode,
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        if let context = appError.context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        if let underlying = appError.underlying {
            details["underlying_domain"] = underlying.domain
            details["underlying_code"] = String(underlying.code)
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                details["underlying_description"] = description
            }
        }
        return RealtimeErrorPayload(
            message: appError.userFacingMessage,
            details: details
        )
    }

    func failAll(error: Error) async {
        let pendingModels = modelContinuations
        modelContinuations.removeAll()
        pendingModels.values.forEach { $0.resume(throwing: error) }

        let pendingResponses = responseContinuations
        responseContinuations.removeAll()
        let payload = failurePayload(for: error)
        for (responseID, continuation) in pendingResponses {
            let conversationID = responseContexts[responseID]?.conversationID ?? uuidProvider()
            continuation.yield(
                .failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: payload,
                        updatedAt: dateProvider()
                    )
                )
            )
            continuation.finish()
        }

        responseByConversation.removeAll()
        responseCommands.removeAll()
        responseContexts.removeAll()
    }
}
