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
    private var connectionByConversation: [UUID: UUID] = [:]
    private var conversationsByConnection: [UUID: Set<UUID>] = [:]
    private var disconnectTokens: [UUID: DisconnectHookToken] = [:]
    private var observersByResponse: [UUID: Task<Void, Never>] = [:]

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

        if request.isNewConversation {
            let tempConversation = TempConversationSnapshot(
                id: request.conversationID,
                title: nil,
                createdAt: request.createdAt,
                lastActivityAt: request.createdAt,
                state: .sending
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
                    .sending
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

        do {
            try await conversations.updateState(
                request.conversationID,
                .sending
            )
            await broadcastStateChange(conversationId: request.conversationID)
        } catch {
            logger.error(
                "Failed to update conversation state to sending",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func submit(_ request: ServerBackedMessageSubmitRequest) async throws -> ServerBackedMessageSubmitResult {
        guard request.items.isEmpty == false else {
            return ServerBackedMessageSubmitResult(messageIDs: [])
        }

        let session = await sessionState(for: request.provider)
        await chatClient.setConversationContext(
            request.conversationID,
            request.provider,
            session
        )

        if let connectionId = request.currentConnectionID {
            await trackConnection(
                connectionId: connectionId,
                conversationId: request.conversationID
            )
            await ensureDisconnectHook(for: connectionId)
        } else {
            await clearConnectionTracking(for: request.conversationID)
        }

        guard let replyTo = request.items.last?.id else {
            throw ServerBackedMessageFacetError.invalidSubmission("Missing message_id for response correlation")
        }

        let itemsEvent = ConversationItemsCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            items: request.items
        )

        let responseEvent = ConversationResponseCreateEvent(
            request_id: request.requestID,
            conversation_id: request.conversationID,
            reply_to: replyTo,
            response_id: request.responseID,
            model: request.model,
            params: request.params
        )

        let inferenceTask: Task<LlmResponseResult, Error>
        do {
            inferenceTask = try await chatClient.submit(
                itemsEvent,
                responseEvent,
                request.currentConnectionID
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

        do {
            try await conversations.updateState(
                request.conversationID,
                .streaming
            )
            await broadcastStateChange(conversationId: request.conversationID)
        } catch {
            logger.error(
                "Failed to mark conversation streaming",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        observeInferenceResult(
            task: inferenceTask,
            request: request
        )

        return ServerBackedMessageSubmitResult(
            messageIDs: request.items.map(\.id)
        )
    }

    func cancelActiveForConnection(_ connectionId: UUID) async {
        await cancelConversations(for: connectionId)
    }

    private func handleSubmissionFailure(
        conversationId: UUID,
        error: Error
    ) async {
        let message = submissionErrorMessage(from: error)
        logger.error(
            "Failed to submit provider response",
            metadata: [
                "conversationId": .string(conversationId.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        do {
            try await conversations.updateState(
                conversationId,
                .error(message)
            )
            await broadcastStateChange(conversationId: conversationId)
        } catch {
            logger.error(
                "Failed to apply error state after submission failure",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        await clearConnectionTracking(for: conversationId)
    }

    private func handleCompletion(
        conversationId: UUID,
        connectionId: UUID?
    ) async {
        do {
            try await conversations.updateState(
                conversationId,
                .idle
            )
            await broadcastStateChange(conversationId: conversationId)
        } catch {
            logger.error(
                "Failed to mark conversation idle after completion",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        if let _ = connectionId {
            _ = await clearConnectionTracking(for: conversationId)
        } else {
            await clearConnectionTracking(for: conversationId)
        }
    }

    private func handleSubmissionCancellation(conversationId: UUID) async {
        logger.debug(
            "Submission cancelled",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        let targetState: ConversationState
        do {
            let hasPending = try await tempHistory.hasPendingMessages(conversationId)
            targetState = hasPending ? .sending : .idle
        } catch {
            logger.error(
                "Failed to inspect pending temp messages",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            targetState = .idle
        }
        do {
            try await conversations.updateState(
                conversationId,
                targetState
            )
            await broadcastStateChange(conversationId: conversationId)
        } catch {
            logger.error(
                "Failed to reset state after submission cancellation",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        await clearConnectionTracking(for: conversationId)
    }

    private func handleSessionUnavailable(conversationId: UUID) async {
        logger.debug(
            "Submission deferred: session unavailable",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )

        do {
            try await conversations.updateState(
                conversationId,
                .sending
            )
            await broadcastStateChange(conversationId: conversationId)
        } catch {
            logger.error(
                "Failed to maintain sending state after session unavailability",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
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

    private func broadcastStateChange(conversationId: UUID) async {
        do {
            if let snapshot = try await conversations.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to broadcast conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func handleMessageCreated(_ event: ConversationItemAddedEvent) async {
        logger.info(
            "Promoting temp message after conversation.item.added",
            metadata: [
                "conversationId": .string(event.conversationID.uuidString),
                "messageId": .string(event.messageID.uuidString),
                "role": .string(event.role.rawValue)
            ]
        )
        let tempMessage = TempMessageSnapshot(
            id: event.messageID,
            conversationId: event.conversationID,
            role: event.role,
            text: event.text,
            createdAt: event.createdAt,
            updatedAt: event.updatedAt,
            isAcknowledged: true
        )

        let durableMessage = MessageSnapshot(
            id: event.messageID,
            conversationId: event.conversationID,
            seq: event.seq,
            isDeleted: event.isDeleted,
            role: event.role,
            text: event.text,
            createdAt: event.createdAt,
            updatedAt: event.updatedAt
        )

        do {
            try await tempHistory.createMessage(tempMessage)
        } catch {
            logger.debug(
                "Temp message already exists",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "messageId": .string(event.messageID.uuidString)
                ]
            )
        }

        do {
            _ = try await tempHistory.promoteMessage(tempMessage, durableMessage)
            logger.debug(
                "Temp message promotion completed",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "messageId": .string(event.messageID.uuidString)
                ]
            )
        } catch {
            logger.error(
                "Failed to promote temp message",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "messageId": .string(event.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await conversations.markActivity(event.conversationID, event.updatedAt)
        } catch {
            logger.error(
                "Failed to mark activity for message",
                metadata: [
                    "conversationId": .string(event.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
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
        if event.conversation.state != .streaming {
            await clearConnectionTracking(for: event.conversation.id)
        }
    }

    func handleConversationDeleted(_ event: ConversationDeletedEvent) async {
        await clearConnectionTracking(for: event.conversationID)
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
        case .sending:
            return .string("sending")
        case .streaming:
            return .string("streaming")
        case let .error(message):
            return .string("error:\(message)")
        }
    }
}

private extension ServerBackedMessageFacet {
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
            await handleMessageCreated(message)
            await handleCompletion(
                conversationId: completion.conversationID,
                connectionId: request.currentConnectionID
            )

        case let .failed(payload):
            await handleSubmissionFailure(
                conversationId: payload.conversationID,
                error: RemoteInferenceError(message: payload.error.message)
            )

        case let .cancelled(payload):
            guard payload.conversationID == request.conversationID else { return }
            await handleSubmissionCancellation(conversationId: payload.conversationID)
        }
    }

    func sessionState(for provider: ProviderSnapshot) async -> SessionState? {
        do {
            return try await inferenceSessions.withActiveSession(
                capability: .llm
            ) { lease -> SessionState? in
                guard let linkedProvider = lease.state.provider, linkedProvider.id == provider.id else {
                    return nil
                }
                return lease.state
            }
        } catch {
            return nil
        }
    }

    func trackConnection(connectionId: UUID, conversationId: UUID) async {
        if let existing = connectionByConversation[conversationId], existing != connectionId {
            await clearConnectionTracking(for: conversationId)
        }

        connectionByConversation[conversationId] = connectionId
        var conversations = conversationsByConnection[connectionId] ?? []
        conversations.insert(conversationId)
        conversationsByConnection[connectionId] = conversations
    }

    func ensureDisconnectHook(for connectionId: UUID) async {
        guard disconnectTokens[connectionId] == nil else { return }
        guard let token = await inferenceSessions.addBeforeDisconnectHook(
            .llm,
            connectionId,
            { [weak self] in
                await self?.cancelConversations(for: connectionId)
            }
        ) else {
            return
        }

        disconnectTokens[connectionId] = token
    }

    func cancelConversations(for connectionId: UUID) async {
        guard let conversations = conversationsByConnection[connectionId], conversations.isEmpty == false else {
            return
        }

        await chatClient.cancelActive(nil, connectionId)

        guard let activeConversations = conversationsByConnection[connectionId],
              activeConversations.isEmpty == false else {
            return
        }

        for conversationId in activeConversations {
            guard connectionByConversation[conversationId] == connectionId else { continue }
            await handleSubmissionCancellation(conversationId: conversationId)
        }
    }

    @discardableResult
    func clearConnectionTracking(for conversationId: UUID) async -> UUID? {
        guard let connectionId = connectionByConversation.removeValue(forKey: conversationId) else {
            return nil
        }

        var conversations = conversationsByConnection[connectionId] ?? []
        conversations.remove(conversationId)

        if conversations.isEmpty {
            conversationsByConnection.removeValue(forKey: connectionId)
            if let token = disconnectTokens.removeValue(forKey: connectionId) {
                await inferenceSessions.removeBeforeDisconnectHook(token)
            }
        } else {
            conversationsByConnection[connectionId] = conversations
        }

        return connectionId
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
