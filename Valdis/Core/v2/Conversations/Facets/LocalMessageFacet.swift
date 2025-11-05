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

        await inferenceStore.setConnection(
            conversationId: request.conversationID,
            connectionId: request.source.connectionId
        )

        do {
            try await conversationRepo.updateState(
                conversationId: request.conversationID,
                state: .streaming
            )
            if let snapshot = try await conversationRepo.snapshot(request.conversationID) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to update conversation state to streaming",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            let sessionState: SessionState?
            if let providedSession = request.session {
                sessionState = providedSession
            } else {
                sessionState = await inferenceSessions.current(Capability.llm)
            }
            try await inferenceRunner.run(
                InferenceRequest(
                    provider: request.provider,
                    session: sessionState,
                    conversationId: request.conversationID,
                    prompt: prompt,
                    model: model,
                    params: request.params,
                    initiatingConnectionId: request.source.connectionId,
                    requestID: request.requestID,
                    responseID: request.responseID,
                    replyToMessageID: request.replyTo ?? request.items.last?.id ?? request.requestID
                )
            )
        } catch {
            logger.error(
                "Inference runner failed",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await applyErrorState(
                conversationId: request.conversationID,
                connectionId: request.source.connectionId,
                message: error.localizedDescription
            )
        }
    }

    func cancelActiveForConnection(_ connectionId: UUID) async {
        let conversations = await inferenceStore.conversations(for: connectionId)
        guard conversations.isEmpty == false else { return }

        for conversationId in conversations {
            let didCancel = await inferenceStore.cancel(
                conversationId: conversationId,
                matching: connectionId
            )

            if didCancel == false {
                continue
            }

            let hasActive = await inferenceStore.hasActiveInference(for: conversationId)
            if hasActive {
                continue
            }

            if let currentConnection = await inferenceStore.activeConnectionId(for: conversationId) {
                if currentConnection != connectionId {
                    continue
                }
            }

            do {
                try await conversationRepo.updateState(
                    conversationId: conversationId,
                    state: .idle
                )
                if let snapshot = try await conversationRepo.snapshot(conversationId) {
                    await eventEmitter.sendConversationStateChanged(
                        ConversationDTO(snapshot: snapshot),
                        excluding: nil
                    )
                }
            } catch {
                logger.error(
                    "Failed to reset conversation after disconnect",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }
}

private extension LocalMessageFacet {
    @discardableResult
    func ingestMessages(_ request: LocalMessageRequest) async throws -> Bool {
        await inferenceStore.setConnection(
            conversationId: request.conversationID,
            connectionId: request.source.connectionId
        )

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
}

enum LocalMessageFacetError: LocalizedError, Equatable, Sendable {
    case serverBackedProvider(kind: ProviderKind)
    case missingModel

    var errorDescription: String? {
        switch self {
        case let .serverBackedProvider(kind):
            return "Provider \(kind.rawValue) is server-backed and cannot be used in local mode."
        case .missingModel:
            return "Model is required to start local inference."
        }
    }
}
