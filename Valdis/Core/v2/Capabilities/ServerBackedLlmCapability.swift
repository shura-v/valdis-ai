import Foundation
import Logging
import os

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

private typealias MetadataValue = Logging.Logger.MetadataValue

final actor ServerBackedLlmCapability: LlmCapability {
    private struct ModelRequestState {
        var continuations: [UUID: CheckedContinuation<[LlmModel], Error>] = [:]
        var dispatchTasks: [UUID: Task<Void, Never>] = [:]
        var cancelledRequestIDs: Set<UUID> = []
    }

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

        func metadata(_ extra: Logging.Logger.Metadata = [:]) -> Logging.Logger.Metadata {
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
    private let logger: Logging.Logger
    private let provisioning: ModelProvisioning?
    private let conversationsFacetRef: LlmConversationsFacet?
    private let modelRequests = OSAllocatedUnfairLock(initialState: ModelRequestState())

    private var responseCommands: [UUID: UUID] = [:]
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
        logger: Logging.Logger = Logging.Logger(label: "Capabilities.ServerBackedLlmCapability")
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

}

private extension ServerBackedLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()

        if modelRequests.withLock({ state in
            state.continuations[request.requestID] != nil
        }) {
            throw AppError(code: .inference(.concurrentRequests))
        }

        let context = LogMetadataContext(snapshot: snapshot, commandID: request.requestID)
        let logger = self.logger
        let requestID = request.requestID

        await ServerBackedLlmListModelsCounter.shared.increment()

        return try await withTaskCancellationHandler {
            let waitForResponse: @Sendable () async throws -> [LlmModel] = {
                try await withCheckedThrowingContinuation { continuation in
                    let dispatchTask = Task { [request, context] in
                        await self.dispatchModelList(request: request, context: context)
                    }

                    let shouldResumeCancelled = self.modelRequests.withLock { state in
                        if state.cancelledRequestIDs.remove(request.requestID) != nil {
                            return true
                        }
                        state.continuations[request.requestID] = continuation
                        state.dispatchTasks[request.requestID] = dispatchTask
                        return false
                    }

                    if shouldResumeCancelled {
                        dispatchTask.cancel()
                        continuation.resume(throwing: CancellationError())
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
                            error: AppError(code: .network(.timedOut))
                        )
                        throw AppError(code: .network(.timedOut))
                    }

                    guard let result = try await group.next() else {
                        throw CancellationError()
                    }

                    return result
                }
            }

            return try await waitForResponse()
        } onCancel: { [requestID] in
            self.markModelRequestCancelled(id: requestID)
            transport.cancel(id: .command(requestID))
            Task {
                await self.cancelModelDispatch(id: requestID)
                await self.failModelRequest(id: requestID, error: CancellationError())
            }
        }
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
            throw AppError(code: .inference(.concurrentRequests))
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
            throw AppError(code: .inference(.concurrentRequests))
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
            request_id: cancellationCommandID,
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
        await failAll(error: AppError(code: .realtime(.sessionUnavailable)))
    }

    private func dispatchModelList(
        request: LlmModelListRequest,
        context: LogMetadataContext
    ) async {
        do {
            let envelope = ProviderTagsRequestEvent(request_id: request.requestID.uuidString)
            logger.debug(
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
            await failAll(
                error: disconnection.appError
                    ?? AppError(code: .realtime(.sessionUnavailable))
            )

        case let .providerTagsResponse(response):
            guard let requestID = UUID(uuidString: response.requestID) else { return }
            if let errorPayload = response.error {
                logger.warning(
                    "server_backed_tags_response_failed",
                    metadata: [
                        "requestId": .string(requestID.uuidString),
                        "error": .string(errorPayload.message)
                    ]
                )
                await failModelRequest(
                    id: requestID,
                    error: AppError.from(realtimePayload: errorPayload)
                )
                break
            }
            let continuation = modelRequests.withLock { state in
                state.dispatchTasks.removeValue(forKey: requestID)
                return state.continuations.removeValue(forKey: requestID)
            }
            logger.info(
                "server_backed_tags_response_received",
                metadata: [
                    "requestId": .string(requestID.uuidString),
                    "modelCount": .stringConvertible(response.models.count)
                ]
            )
            if let continuation {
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
                    throw AppError(code: .provider(.invalidResponse))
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
            await handleTopLevelRealtimeError(errorPayload)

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

    func failModelRequest(id: UUID, error: Error) async {
        logger.warning(
            "server_backed_tags_failed",
            metadata: [
                "requestId": .string(id.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        let continuation = modelRequests.withLock { state in
            state.dispatchTasks.removeValue(forKey: id)?.cancel()
            let continuation = state.continuations.removeValue(forKey: id)
            if continuation == nil, error is CancellationError {
                state.cancelledRequestIDs.insert(id)
            } else {
                state.cancelledRequestIDs.remove(id)
            }
            return continuation
        }
        guard let continuation else { return }
        continuation.resume(throwing: error)
    }

    nonisolated func markModelRequestCancelled(id: UUID) {
        modelRequests.withLock { state in
            guard state.continuations[id] == nil else { return }
            state.cancelledRequestIDs.insert(id)
        }
    }

    func cancelModelDispatch(id: UUID) async {
        modelRequests.withLock { state in
            state.dispatchTasks.removeValue(forKey: id)?.cancel()
        }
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
                request_id: cancellationCommandID,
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

    private func handleTopLevelRealtimeError(_ errorPayload: RealtimeErrorPayload) async {
        let appError = AppError.from(realtimePayload: errorPayload)

        guard let rawRequestID = errorPayload.request_id,
              let requestID = UUID(uuidString: rawRequestID)
        else {
            logger.warning(
                "Failing all pending requests for unscoped top-level realtime error",
                metadata: [
                    "message": .string(errorPayload.message)
                ]
            )
            await failAll(error: appError)
            return
        }

        if modelRequests.withLock({ state in state.continuations[requestID] != nil }) {
            await failModelRequest(id: requestID, error: appError)
            return
        }

        guard let responseID = responseCommands.first(where: { $0.value == requestID })?.key else {
            logger.warning(
                "Ignoring unmatched top-level realtime error",
                metadata: [
                    "requestId": .string(rawRequestID),
                    "message": .string(errorPayload.message)
                ]
            )
            return
        }

        let responseContext = responseContexts[responseID]
        await failResponse(
            responseID: responseID,
            error: appError,
            context: LogMetadataContext(
                snapshot: snapshot,
                conversationID: responseContext?.conversationID,
                responseID: responseID,
                commandID: requestID
            )
        )
    }

    func failAll(error: Error) async {
        let pendingModels = modelRequests.withLock { state in
            let pending = state.continuations
            let dispatchTasks = state.dispatchTasks.values
            state.continuations.removeAll()
            state.dispatchTasks.removeAll()
            for task in dispatchTasks {
                task.cancel()
            }
            return pending
        }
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
