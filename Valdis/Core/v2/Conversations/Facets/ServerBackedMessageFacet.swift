import Foundation
import Logging

actor ServerBackedMessageFacet {
    private let conversations: ConversationsClient
    private let tempHistory: StorageTempHistoryClient
    private let chatClient: ChatClient
    private let dateProvider: DateProvider
    private let eventEmitter: any RealtimeEventEmitting
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient
    private var observersByResponse: [UUID: Task<Void, Never>] = [:]
    private var latestSessionState: SessionState?
    private var sessionObservationTask: Task<Void, Never>?

    init(
        conversations: ConversationsClient,
        tempHistory: StorageTempHistoryClient,
        chatClient: ChatClient,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider = .live,
        logger: Logger = Logger(label: "Conversations.ServerBackedMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) {
        self.conversations = conversations
        self.tempHistory = tempHistory
        self.chatClient = chatClient
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        Task { [weak self] in
            await self?.startSessionObservation()
        }
    }

    func stage(_ request: ServerBackedMessageStageRequest) async throws {
        let provider = request.provider
        guard provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(provider.conversationAuthority)
        }

        let session = await sessionState(for: provider)
        await chatClient.setConversationContext(
            request.conversationID,
            provider,
            session
        )

        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false else {
            logger.debug(
                "Skipping stage: empty message",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return
        }

        logger.info(
            "Stage request started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "providerId": uuidMetadata(provider.id),
                    "messageId": uuidMetadata(request.messageID),
                    "isNewConversation": boolMetadata(request.isNewConversation),
                    "textLength": .string("\(trimmedText.count)")
                ]
            )
        )

        if request.isNewConversation {
            logger.info(
                "Staging new conversation",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "providerId": uuidMetadata(provider.id),
                        "messageId": uuidMetadata(request.messageID)
                    ]
                )
            )
            let tempConversation = TempConversationSnapshot(
                id: request.conversationID,
                title: nil,
                createdAt: request.createdAt,
                lastActivityAt: request.createdAt,
                state: .idle
            )

            do {
                try await tempHistory.createConversation(tempConversation)
            } catch {
                logger.warning(
                    "Failed to create temp conversation",
                    metadata: [
                        "conversationId": .string(request.conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }

            do {
                try await conversations.createWithId(
                    request.conversationID,
                    nil,
                    request.createdAt,
                    .idle
                )
            } catch {
                try? await tempHistory.deleteConversation(request.conversationID)
                throw ServerBackedMessageFacetError.conversationCreationFailed(
                    id: request.conversationID,
                    message: String(describing: error)
                )
            }
        }

        let tempMessage = TempMessageSnapshot(
            id: request.messageID,
            conversationId: request.conversationID,
            role: .user,
            text: trimmedText,
            createdAt: request.createdAt,
            updatedAt: request.createdAt,
            isAcknowledged: false
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.warning(
                "Failed to create temp message",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "messageId": .string(request.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(
                request.conversationID,
                request.createdAt
            )
        } catch {
            logger.error(
                "Failed to mark activity",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        if let snapshot = try? await conversations.snapshot(request.conversationID) {
            await emitStateChange(snapshot: snapshot, source: "stage")
        }
    }

    func submit(_ request: ServerBackedMessageSubmitRequest) async throws -> ServerBackedMessageSubmitResult {
        guard request.items.isEmpty == false else {
            return ServerBackedMessageSubmitResult(messageIDs: [])
        }

        logger.info(
            "Submit request started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "providerId": uuidMetadata(request.provider.id),
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID),
                    "itemCount": .string("\(request.items.count)")
                ]
            )
        )

        let session = await sessionState(for: request.provider)
        await chatClient.setConversationContext(
            request.conversationID,
            request.provider,
            session
        )

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: request.responseID,
            reply_to: nil,
            model: request.model,
            params: request.params
        )

        let itemsEvent = ConversationItemsCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            items: request.items,
            create_response: responseEnvelope
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        do {
            logger.info(
                "Dispatching submit request to chat client",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "requestId": uuidMetadata(request.requestID),
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            inferenceTask = try await chatClient.submit(itemsEvent)
            logger.info(
                "Submit request enqueued",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "requestId": uuidMetadata(request.requestID),
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
        } catch let error as CancellationError {
            await handleSubmissionCancellation(conversationId: request.conversationID)
            throw error
        } catch let error as ChatClientError {
            switch error {
            case .sessionUnavailable, .sessionNotConnected:
                await handleSessionUnavailable(conversationId: request.conversationID)
            default:
                await handleSubmissionFailure(
                    conversationId: request.conversationID,
                    error: error
                )
            }
            throw error
        } catch {
            await handleSubmissionFailure(
                conversationId: request.conversationID,
                error: error
            )
            throw error
        }

        logger.info(
            "Awaiting conversation.updated for streaming state",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "requestId": uuidMetadata(request.requestID),
                    "responseId": uuidMetadata(request.responseID)
                ]
            )
        )

        observeInferenceResult(
            task: inferenceTask,
            request: request
        )
        logger.info(
            "Inference observation started",
            metadata: conversationMetadata(
                request.conversationID,
                extra: [
                    "responseId": uuidMetadata(request.responseID),
                    "requestId": uuidMetadata(request.requestID)
                ]
            )
        )

        return ServerBackedMessageSubmitResult(
            messageIDs: request.items.map(\.id)
        )
    }

    func resumeResponse(_ request: ServerBackedResponseResumeRequest) async throws {
        guard request.provider.conversationAuthority.isServerBacked else {
            throw ServerBackedMessageFacetError.unsupportedAuthority(request.provider.conversationAuthority)
        }

        let session = await sessionState(for: request.provider)
        await chatClient.setConversationContext(
            request.conversationID,
            request.provider,
            session
        )

        let responseEvent = ConversationResponseCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            reply_to: request.replyTo,
            response_id: request.responseID,
            model: request.model,
            params: request.params
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        do {
            logger.info(
                "Dispatching resume response",
                metadata: conversationMetadata(
                    request.conversationID,
                    extra: [
                        "requestId": uuidMetadata(request.requestID),
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            inferenceTask = try await chatClient.resume(responseEvent)
        } catch let error as ChatClientError {
            switch error {
            case .sessionUnavailable, .sessionNotConnected:
                await handleSessionUnavailable(conversationId: request.conversationID)
            default:
                await handleSubmissionFailure(conversationId: request.conversationID, error: error)
            }
            throw error
        } catch {
            await handleSubmissionFailure(conversationId: request.conversationID, error: error)
            throw error
        }

        let trackingRequest = ServerBackedMessageSubmitRequest(
            provider: request.provider,
            conversationID: request.conversationID,
            requestID: request.requestID,
            responseID: request.responseID,
            items: [],
            model: request.model,
            params: request.params
        )
        observeInferenceResult(task: inferenceTask, request: trackingRequest)
    }

    deinit {
        sessionObservationTask?.cancel()
    }

    private func handleSubmissionFailure(
        conversationId: UUID,
        error: Error
    ) async {
        logger.error(
            "Failed to submit provider response",
            metadata: [
                "conversationId": .string(conversationId.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_failed")
        }
    }

    private func handleCompletion(
        conversationId: UUID
    ) async {
        logger.info(
            "Submission completed",
            metadata: conversationMetadata(
                conversationId,
                extra: [:]
            )
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_completed")
        }

    }

    private func handleSubmissionCancellation(conversationId: UUID) async {
        logger.debug(
            "Submission cancelled",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "submit_cancelled")
        }
    }

    private func handleSessionUnavailable(conversationId: UUID) async {
        logger.debug(
            "Submission deferred: session unavailable",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        if let snapshot = try? await conversations.snapshot(conversationId) {
            await emitStateChange(snapshot: snapshot, source: "session_unavailable")
        }
    }

    private func submissionErrorMessage(from error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           localized.isEmpty == false {
            return localized
        }
        let fallback = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "Provider request failed" : fallback
    }

    func handleMessageCreated(_ event: ConversationItemAddedEvent) async {
        await promoteMessage(
            payload: MessagePayload(
                id: event.messageID,
                conversationId: event.conversationID,
                seq: event.seq,
                isDeleted: event.isDeleted,
                role: event.role,
                text: event.text,
                createdAt: event.createdAt,
                updatedAt: event.updatedAt
            ),
            source: "message_created_event"
        )
    }

    func handleMessageUpdated(_ event: ConversationItemUpdatedEvent) async {
        let message = event.message
        await promoteMessage(
            payload: MessagePayload(
                id: message.id,
                conversationId: event.conversation_id,
                seq: message.seq,
                isDeleted: message.is_deleted,
                role: message.role,
                text: message.text,
                createdAt: message.created_at,
                updatedAt: message.updated_at
            ),
            source: "message_updated_event"
        )
    }

    private func promoteMessage(
        payload: MessagePayload,
        source: String
    ) async {
        logger.info(
            "Promoting temp message",
            metadata: [
                "conversationId": .string(payload.conversationId.uuidString),
                "messageId": .string(payload.id.uuidString),
                "role": .string(payload.role.rawValue),
                "seq": .stringConvertible(payload.seq),
                "source": .string(source)
            ]
        )

        let tempMessage = TempMessageSnapshot(
            id: payload.id,
            conversationId: payload.conversationId,
            role: payload.role,
            text: payload.text,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt,
            isAcknowledged: true
        )

        let durableMessage = MessageSnapshot(
            id: payload.id,
            conversationId: payload.conversationId,
            seq: payload.seq,
            isDeleted: payload.isDeleted,
            role: payload.role,
            text: payload.text,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.debug(
                "Temp message already exists",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString)
                ]
            )
        }

        do {
            let result = try await tempHistory.promoteMessage(tempMessage, durableMessage)
            logger.info(
                "Temp message promotion completed",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString),
                    "seq": .stringConvertible(durableMessage.seq),
                    "cursorTimestamp": .string("\(result.cursor.lastSyncTimestamp.timeIntervalSince1970)"),
                    "didAdvanceCursor": boolMetadata(result.didAdvanceCursor)
                ]
            )
        } catch {
            logger.error(
                "Failed to promote temp message",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "messageId": .string(payload.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(payload.conversationId, payload.updatedAt)
        } catch {
            logger.error(
                "Failed to mark activity",
                metadata: [
                    "conversationId": .string(payload.conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        if let snapshot = try? await conversations.snapshot(payload.conversationId) {
            await emitStateChange(snapshot: snapshot, source: source)
        }
    }

    private struct MessagePayload {
        var id: UUID
        var conversationId: UUID
        var seq: Int
        var isDeleted: Bool
        var role: MessageRole
        var text: String
        var createdAt: Date
        var updatedAt: Date
    }

    func handleConversationCreated(_ event: ConversationCreatedEvent) async {
        if let dto = event.conversation {
            let snapshots = snapshots(from: dto)
            await promoteConversation(temp: snapshots.temp, durable: snapshots.durable)
            await importConversation(dto)
        } else {
            let now = dateProvider.now()
            let temp = TempConversationSnapshot(
                id: event.conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .idle
            )
            let durable = temp.toConversationSnapshot(isDeleted: false)
            await promoteConversation(temp: temp, durable: durable)
        }
    }

    func handleConversationUpdated(_ event: ConversationUpdatedEvent) async {
        logger.info(
            "Promoting conversation after conversation.updated",
            metadata: [
                "conversationId": .string(event.conversation_id.uuidString),
                "state": conversationStateMetadata(event.conversation.state)
            ]
        )
        let snapshots = snapshots(from: event.conversation)
        await promoteConversation(temp: snapshots.temp, durable: snapshots.durable)
        await importConversation(event.conversation)
        await emitStateChange(snapshot: snapshots.durable, source: "conversation_updated_event")
    }

    func handleConversationDeleted(_ event: ConversationDeletedEvent) async {
        do {
            try await tempHistory.deleteConversation(event.conversationID)
        } catch {
            logger.warning(
                "Failed to delete temp conversation",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            _ = try await conversations.delete(event.conversationID)
        } catch {
            logger.warning(
                "Failed to delete durable conversation",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func snapshots(from dto: ConversationDTO) -> (temp: TempConversationSnapshot, durable: ConversationSnapshot) {
        let durable = ConversationSnapshot(
            id: dto.id,
            title: dto.title,
            createdAt: dto.created_at,
            lastActivityAt: dto.last_activity_at,
            state: dto.state,
            isDeleted: dto.is_deleted
        )

        let temp = TempConversationSnapshot(
            id: durable.id,
            title: durable.title,
            createdAt: durable.createdAt,
            lastActivityAt: durable.lastActivityAt,
            state: durable.state
        )

        return (temp, durable)
    }

    private func promoteConversation(
        temp: TempConversationSnapshot,
        durable: ConversationSnapshot
    ) async {
        do {
            try await tempHistory.promoteConversation(temp, durable)
        } catch {
            logger.error(
                "Failed to promote conversation",
                metadata: [
                    "conversationId": .string(durable.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func importConversation(_ dto: ConversationDTO) async {
        do {
            try await conversations.importConversation(dto)
        } catch {
            logger.error(
                "Failed to import conversation",
                metadata: [
                    "conversationId": .string(dto.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func conversationStateMetadata(_ state: ConversationState) -> Logger.MetadataValue {
        switch state {
        case .idle:
            return .string("idle")
        case .streaming:
            return .string("streaming")
        case let .error(message):
            return .string("error:\(message)")
        }
    }

    private func emitStateChange(snapshot: ConversationSnapshot, source: String) async {
        logger.debug(
            "Emitting local conversation.updated",
            metadata: [
                "conversationId": .string(snapshot.id.uuidString),
                "source": .string(source),
                "state": conversationStateMetadata(snapshot.state)
            ]
        )
        await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
    }
}

private extension ServerBackedMessageFacet {
    func startSessionObservation() async {
        guard sessionObservationTask == nil else { return }
        sessionObservationTask = Task {
            await self.observeSessionStateChanges()
        }
    }

    func observeInferenceResult(
        task: Task<LlmResponseResult, Error>,
        request: ServerBackedMessageSubmitRequest
    ) {
        observersByResponse[request.responseID]?.cancel()
        let observer = Task<Void, Never> { [weak self] in
            guard let self else { return }
            do {
                let result = try await task.value
                await self.handleInferenceResult(result, request: request)
            } catch is CancellationError {
                await self.handleSubmissionCancellation(conversationId: request.conversationID)
            } catch {
                await self.handleSubmissionFailure(
                    conversationId: request.conversationID,
                    error: error
                )
            }
            await self.removeObserver(responseID: request.responseID)
        }
        observersByResponse[request.responseID] = observer
    }

    func removeObserver(responseID: UUID) {
        observersByResponse.removeValue(forKey: responseID)
    }

    func handleInferenceResult(
        _ result: LlmResponseResult,
        request: ServerBackedMessageSubmitRequest
    ) async {
        switch result {
        case let .completed(message, completion):
            guard completion.conversationID == request.conversationID else { return }
            logger.info(
                "Inference completed",
                metadata: conversationMetadata(
                    completion.conversationID,
                    extra: [
                        "messageId": uuidMetadata(message.messageID),
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            await handleMessageCreated(message)
            do {
                try await eventEmitter.sendMessageCreated(
                    message.message,
                    conversationId: message.conversationID
                )
            } catch {
                logger.error(
                    "Failed to emit conversation.item.added after inference completion",
                    metadata: [
                        "conversationId": .string(message.conversationID.uuidString),
                        "messageId": .string(message.messageID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
            await handleCompletion(
                conversationId: completion.conversationID
            )

        case let .failed(payload):
            logger.error(
                "Inference failed",
                metadata: conversationMetadata(
                    payload.conversationID,
                    extra: [
                        "responseId": uuidMetadata(request.responseID),
                        "error": .string(payload.error.message)
                    ]
                )
            )
            await handleSubmissionFailure(
                conversationId: payload.conversationID,
                error: RemoteInferenceError(message: payload.error.message)
            )

        case let .cancelled(payload):
            guard payload.conversationID == request.conversationID else { return }
            logger.info(
                "Inference cancelled",
                metadata: conversationMetadata(
                    payload.conversationID,
                    extra: [
                        "responseId": uuidMetadata(request.responseID)
                    ]
                )
            )
            await handleSubmissionCancellation(conversationId: payload.conversationID)
        }
    }

    func sessionState(for provider: ProviderSnapshot) async -> SessionState? {
        do {
            return try await inferenceSessions.withActiveSession(
                capability: .llm
            ) { state -> SessionState? in
                guard let linkedProvider = state.provider, linkedProvider.id == provider.id else {
                    return nil
                }
                return state
            }
        } catch {
            return nil
        }
    }

    private func observeSessionStateChanges() async {
        let stream = capabilitySessions.observe(.llm)
        for await state in stream {
            await handleSessionStateChanged(state)
        }
    }

    private func handleSessionStateChanged(_ state: SessionState) async {
        let previousState = latestSessionState
        latestSessionState = state

        guard let previousState else { return }

        let providerChanged = previousState.provider?.id != state.provider?.id
        let lostConnection = previousState.isConnected && state.isConnected == false
        guard providerChanged || lostConnection else { return }

        if providerChanged {
            logger.info(
                "Provider changed; clearing tracked submissions",
                metadata: ["reason": .string("provider_changed")]
            )
        } else if lostConnection {
            logger.info(
                "Session transitioned away from connected; clearing tracked submissions",
                metadata: ["reason": .string("session_transition")]
            )
        }
    }

    func conversationMetadata(
        _ conversationId: UUID,
        extra: Logger.Metadata = [:]
    ) -> Logger.Metadata {
        var metadata = extra
        metadata["conversationId"] = uuidMetadata(conversationId)
        return metadata
    }

    func uuidMetadata(_ id: UUID) -> Logger.MetadataValue {
        .string(id.uuidString.lowercased())
    }

    func boolMetadata(_ value: Bool) -> Logger.MetadataValue {
        .string(value ? "true" : "false")
    }
}

enum ServerBackedMessageFacetError: LocalizedError, Equatable, Sendable {
    case unsupportedAuthority(ConversationAuthority)
    case conversationCreationFailed(id: UUID, message: String)
    case invalidSubmission(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedAuthority(authority):
            return "Unsupported authority: \(authority)"
        case let .conversationCreationFailed(id, message):
            return "Failed to create conversation \(id.uuidString): \(message)"
        case let .invalidSubmission(message):
            return message
        }
    }
}

private struct RemoteInferenceError: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}
