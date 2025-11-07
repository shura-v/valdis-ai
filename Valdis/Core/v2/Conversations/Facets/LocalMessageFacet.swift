import Foundation
import Logging

actor LocalMessageFacet {
    private struct NormalizedItem: Sendable {
        var id: UUID
        var text: String
    }

    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let inferenceRunner: InferenceRunning
    private let eventEmitter: any RealtimeEventEmitting
    private let inferenceStore: InferenceContextStore
    private let dateProvider: DateProvider
    private let logger: Logger
    private let promptBuilder: LocalPromptBuilder
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient
    private var conversationsByConnection: [UUID: Set<UUID>] = [:]
    private var connectionByConversation: [UUID: UUID] = [:]

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceRunner: InferenceRunning,
        eventEmitter: any RealtimeEventEmitting,
        inferenceStore: InferenceContextStore,
        dateProvider: DateProvider,
        promptBuilder: LocalPromptBuilder = LocalPromptBuilder(),
        logger: Logger = Logger(label: "Conversations.LocalMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceRunner = inferenceRunner
        self.eventEmitter = eventEmitter
        self.inferenceStore = inferenceStore
        self.dateProvider = dateProvider
        self.logger = logger
        self.promptBuilder = promptBuilder
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
    }

    func submit(_ request: LocalMessageRequest) async throws {
        let hasNewMessages = try await ingestMessages(request)
        guard hasNewMessages else { return }
        try await startResponse(request)
    }

    func ingest(_ request: LocalMessageRequest) async throws {
        _ = try await ingestMessages(request)
    }

    func startResponse(_ request: LocalMessageRequest) async throws {
        guard let model = request.model, model.isEmpty == false else {
            throw LocalMessageFacetError.missingModel
        }

        let prompt = try await promptBuilder.makePrompt(
            messageRepo: messageRepo,
            conversationId: request.conversationID,
            params: request.params
        )

        guard prompt.isEmpty == false else {
            logger.debug(
                "Skipping inference: empty prompt after normalization",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return
        }

        let leaseConnectionId = request.session?.connectionId ?? request.source.connectionId

        do {
            try await inferenceSessions.withActiveSession(
                capability: .llm,
                connectionId: leaseConnectionId
            ) { [weak self] lease in
                guard let self else { return }
                try await self.startResponse(
                    request: request,
                    prompt: prompt,
                    model: model,
                    lease: lease
                )
            }
        } catch {
            guard let mappedError = mapToLocalError(error) else {
                throw error
            }
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: mappedError))
                ]
            )
            await applyErrorState(
                conversationId: request.conversationID,
                connectionId: request.source.connectionId,
                message: mappedError.localizedDescription
            )
            throw mappedError
        }
    }

    func cancelActiveConversation(_ conversationId: UUID) async {
        await inferenceRunner.cancel(conversationId: conversationId)
        clearConnectionTracking(for: conversationId)
    }
}

private extension LocalMessageFacet {
    @discardableResult
    func ingestMessages(_ request: LocalMessageRequest) async throws -> Bool {
        let normalizedMessages = normalize(items: request.items)
        guard normalizedMessages.isEmpty == false else {
            logger.debug(
                "Skipping message ingest: no normalized messages",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return false
        }

        let now = dateProvider.now()
        let conversationResult = try await ensureConversation(request.conversationID, createdAt: now)

        if let connectionId = request.source.connectionId {
            trackConnection(connectionId: connectionId, conversationId: request.conversationID)
        }

        do {
            try await conversationRepo.markActivity(conversationId: request.conversationID, at: now)
        } catch {
            logger.error(
                "Failed to mark conversation activity",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        let (createdMessages, ignoredMessageIds) = try await persistUserMessages(
            normalizedMessages,
            conversationId: request.conversationID,
            baseline: now
        )

        for ignored in ignoredMessageIds {
            if let connectionId = request.source.connectionId {
                await eventEmitter.sendMessageIgnored(id: ignored, connectionId: connectionId)
            }
        }

        guard createdMessages.isEmpty == false else {
            logger.debug(
                "Skipping ingest: all messages were duplicates",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return false
        }

        if conversationResult == .restored {
            if let snapshot = try await conversationRepo.snapshot(request.conversationID) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        }

        for dto in createdMessages {
            do {
                try await eventEmitter.sendMessageCreated(
                    dto,
                    conversationId: request.conversationID,
                    initiating: request.source.connectionId
                )
            } catch {
                logger.error(
                    "Failed to emit message.created",
                    metadata: [
                        "conversationId": .string(request.conversationID.uuidString),
                        "messageId": .string(dto.id.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }

        do {
            try await conversationRepo.updateState(
                conversationId: request.conversationID,
                state: .sending
            )
            if let snapshot = try await conversationRepo.snapshot(request.conversationID) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to update conversation state to sending",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        return true
    }

    enum ConversationResult {
        case existing
        case created
        case restored
    }

    private func normalize(items: [ConversationItemsCreateEvent.Item]) -> [NormalizedItem] {
        items.compactMap { payload in
            let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return nil }
            return NormalizedItem(id: payload.id, text: trimmed)
        }
    }

    private func ensureConversation(_ id: UUID, createdAt: Date) async throws -> ConversationResult {
        if let deletionState = try await conversationRepo.deletionState(for: id) {
            if deletionState {
                try await conversationRepo.setDeletionState(false, for: [id])
                try await conversationRepo.updateState(conversationId: id, state: .idle)
                return .restored
            }
            return .existing
        }

        try await conversationRepo.create(id: id, createdAt: createdAt, state: .idle)
        return .created
    }

    private func persistUserMessages(
        _ items: [NormalizedItem],
        conversationId: UUID,
        baseline: Date
    ) async throws -> ([MessageDTO], [UUID]) {
        var created: [MessageDTO] = []
        var ignored: [UUID] = []
        var offset: TimeInterval = 0

        for message in items {
            if try await messageRepo.getSnapshot(message.id) != nil {
                ignored.append(message.id)
                continue
            }

            let timestamp = baseline.addingTimeInterval(offset)
            let snapshot = MessageSnapshot(
                id: message.id,
                conversationId: conversationId,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: message.text,
                createdAt: timestamp,
                updatedAt: timestamp
            )
            try await messageRepo.upsert(snapshot)
            let storedSnapshot = try await messageRepo.getSnapshot(message.id) ?? snapshot
            created.append(MessageDTO(snapshot: storedSnapshot))
            offset += 0.001
        }

        return (created, ignored)
    }

    func startResponse(
        request: LocalMessageRequest,
        prompt: String,
        model: String,
        lease: SessionLease<LlmSession>
    ) async throws {
        try validate(state: lease.state)

        var enrichedRequest = request
        enrichedRequest.session = lease.state
        let connectionId = request.source.connectionId ?? lease.state.connectionId

        if let connectionId {
            trackConnection(connectionId: connectionId, conversationId: request.conversationID)
        }

        defer {
            if connectionId != nil {
                clearConnectionTracking(for: request.conversationID)
            }
        }

        await updateConversationState(
            conversationId: request.conversationID,
            state: .streaming
        )

        do {
            try await inferenceRunner.run(
                InferenceRequest(
                    session: lease.state,
                    conversationId: enrichedRequest.conversationID,
                    prompt: prompt,
                    model: model,
                    params: enrichedRequest.params,
                    initiatingConnectionId: connectionId,
                    requestID: enrichedRequest.requestID,
                    responseID: enrichedRequest.responseID,
                    replyToMessageID: enrichedRequest.replyTo ?? enrichedRequest.items.last?.id ?? enrichedRequest.requestID
                )
            )
        } catch {
            logger.error(
                "Inference runner failed",
                metadata: [
                    "conversationId": .string(enrichedRequest.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await applyErrorState(
                conversationId: enrichedRequest.conversationID,
                connectionId: connectionId,
                message: error.localizedDescription
            )
            throw error
        }
    }

    func validate(state: SessionState) throws {
        guard state.capability == .llm else {
            throw LocalMessageFacetError.sessionUnavailable
        }

        guard let sessionProvider = state.provider else {
            throw LocalMessageFacetError.sessionUnavailable
        }

        if sessionProvider.conversationAuthority.isServerBacked {
            throw LocalMessageFacetError.serverBackedProvider(kind: sessionProvider.kind)
        }

        guard state.phase == .connected else {
            throw LocalMessageFacetError.sessionNotConnected(state.phase)
        }

        if sessionProvider.requiresConnection && state.connectionId == nil {
            throw LocalMessageFacetError.sessionUnavailable
        }
    }

    func updateConversationState(conversationId: UUID, state: ConversationState) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: state
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to update conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "targetState": .string("\(state)"),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func mapToLocalError(_ error: Error) -> LocalMessageFacetError? {
        if let local = error as? LocalMessageFacetError {
            return local
        }
        if let inferenceError = error as? InferenceSessionsError {
            switch inferenceError {
            case .unsupportedCapability:
                return .sessionUnavailable
            case .sessionUnavailable:
                return .sessionUnavailable
            case .sessionNotConnected:
                return .sessionNotConnected(.connecting)
            case .providerUnavailable:
                return .sessionUnavailable
            }
        }
        if let runnerError = error as? InferenceRunnerError {
            switch runnerError {
            case .providerUnavailable:
                return .sessionUnavailable
            }
        }
        return nil
    }

    private func applyErrorState(
        conversationId: UUID,
        connectionId: UUID?,
        message: String
    ) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: .error(message)
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
            await eventEmitter.sendError(
                msg: message,
                ws: nil,
                connectionId: connectionId,
                details: ["conversation_id": conversationId.uuidString]
            )
        } catch {
            logger.error(
                "Failed to apply error state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    private func trackConnection(connectionId: UUID, conversationId: UUID) {
        connectionByConversation[conversationId] = connectionId
        var conversations = conversationsByConnection[connectionId] ?? []
        conversations.insert(conversationId)
        conversationsByConnection[connectionId] = conversations
    }

    private func clearConnectionTracking(for conversationId: UUID) {
        guard let connectionId = connectionByConversation.removeValue(forKey: conversationId) else { return }
        var conversations = conversationsByConnection[connectionId] ?? []
        conversations.remove(conversationId)
        if conversations.isEmpty {
            conversationsByConnection.removeValue(forKey: connectionId)
        } else {
            conversationsByConnection[connectionId] = conversations
        }
    }
}

enum LocalMessageFacetError: LocalizedError, Equatable, Sendable {
    case serverBackedProvider(kind: ProviderKind)
    case missingModel
    case sessionUnavailable
    case sessionNotConnected(SessionPhase)

    var errorDescription: String? {
        switch self {
        case let .serverBackedProvider(kind):
            return "Provider \(kind.rawValue) is server-backed and cannot be used in local mode."
        case .missingModel:
            return "Model is required to start local inference."
        case .sessionUnavailable:
            return "Local inference session is currently unavailable."
        case let .sessionNotConnected(phase):
            return "Local inference session is not connected (phase: \(phase.rawValue))."
        }
    }
}
