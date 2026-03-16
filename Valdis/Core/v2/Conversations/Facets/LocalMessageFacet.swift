import Foundation
import Logging

actor LocalMessageFacet {
    private struct NormalizedItem: Sendable {
        var id: UUID
        var text: String
        var kind: MessageKind
        var attachmentIDs: [UUID]
    }

    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let inferenceRunner: InferenceRunning
    private let inferenceEventHandler: any InferenceResponseLifecycleHandling
    private let eventEmitter: any RealtimeEventEmitting
    private let runtimeStore: ConversationRuntimeStore
    private let dateProvider: DateProvider
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient
    private let idGenerator: IdGenerator
    private let titleGenerator: ConversationTitleGenerator?
    private let toolCatalog: ClientToolCatalogClient
    private let defaults: any DefaultsService
    private var activeInferences: [UUID: ActiveInference] = [:]
    private var latestSessionState: SessionState?
    private var sessionObservationTask: Task<Void, Never>?
    private var latestRequests: [UUID: InferenceRequest] = [:]

    private struct ActiveInference {
        var responseID: UUID
        var sessionState: SessionState
    }

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceRunner: InferenceRunning,
        eventEmitter: any RealtimeEventEmitting,
        runtimeStore: ConversationRuntimeStore,
        dateProvider: DateProvider,
        logger: Logger = Logger(label: "Conversations.LocalMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        idGenerator: IdGenerator = .live,
        titleGenerator: ConversationTitleGenerator? = nil,
        toolCatalog: ClientToolCatalogClient = .live(),
        defaults: any DefaultsService = UserDefaultsService()
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceRunner = inferenceRunner
        self.eventEmitter = eventEmitter
        self.runtimeStore = runtimeStore
        self.dateProvider = dateProvider
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        self.idGenerator = idGenerator
        self.titleGenerator = titleGenerator
        self.toolCatalog = toolCatalog
        self.defaults = defaults
        self.inferenceEventHandler = InferenceResponseLifecycleHandler(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            eventEmitter: eventEmitter,
            logger: logger,
            titleGenerator: titleGenerator
        )
        Task { [weak self] in
            await self?.startSessionObservation()
        }
    }

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceRunner: InferenceRunning,
        eventEmitter: any RealtimeEventEmitting,
        runtimeStore: ConversationRuntimeStore,
        dateProvider: DateProvider,
        logger: Logger = Logger(label: "Conversations.LocalMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        idGenerator: IdGenerator = .live,
        titleGenerator: ConversationTitleGenerator? = nil,
        defaults: any DefaultsService = UserDefaultsService(),
        locationAuthorization: LocationAuthorizationClient
    ) {
        self.init(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            inferenceRunner: inferenceRunner,
            eventEmitter: eventEmitter,
            runtimeStore: runtimeStore,
            dateProvider: dateProvider,
            logger: logger,
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions,
            idGenerator: idGenerator,
            titleGenerator: titleGenerator,
            toolCatalog: .live(locationAuthorization: locationAuthorization),
            defaults: defaults
        )
    }

    func submit(_ request: LocalMessageRequest) async throws {
        let hasNewMessages = try await ingestMessages(request)
        guard hasNewMessages else { return }
        try await startResponse(request)
    }

    func edit(_ request: LocalMessageEditRequest) async throws {
        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false else {
            throw LocalMessageFacetError.missingMessageText
        }

        await cancelActiveInferenceIfNeeded(for: request.conversationID)

        let now = dateProvider.now()
        guard let snapshot = try await messageRepo.snapshot(request.messageID) else {
            throw LocalMessageFacetError.messageNotFound
        }
        guard snapshot.conversationId == request.conversationID else {
            throw LocalMessageFacetError.messageOutOfConversation
        }
        guard snapshot.role == .user else {
            throw LocalMessageFacetError.invalidRole
        }

        logger.info(
            "Editing user message",
            metadata: [
                "conversationId": .string(request.conversationID.uuidString),
                "messageId": .string(request.messageID.uuidString),
                "requestId": .string(request.requestID?.uuidString ?? "")
            ]
        )

        guard let updated = try await messageRepo.updateText(
            request.messageID,
            text: trimmedText,
            attachmentIDs: request.attachmentIDs,
            updatedAt: now
        ) else {
            throw LocalMessageFacetError.messageNotFound
        }

        let deleted = try await messageRepo.markDeletedAfter(
            reference: snapshot,
            updatedAt: now
        )

        do {
            try await conversationRepo.markActivity(conversationId: request.conversationID, at: now)
        } catch {
            logger.error(
                "Failed to mark conversation activity after edit",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await eventEmitter.sendMessageUpdated(
                MessageDTO(snapshot: updated),
                conversationId: request.conversationID
            )
            for message in deleted {
                try await eventEmitter.sendMessageUpdated(
                    MessageDTO(snapshot: message),
                    conversationId: request.conversationID
                )
            }
        } catch {
            logger.error(
                "Failed to emit message.update after edit",
                metadata: [
                    "conversationId": .string(request.conversationID.uuidString),
                    "messageId": .string(request.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }
    }

    func ingest(_ request: LocalMessageRequest) async throws {
        _ = try await ingestMessages(request)
    }

    func cancelActiveInference(conversationId: UUID) async {
        logger.info(
            "Stop inference requested",
            metadata: ["conversationId": .string(conversationId.uuidString)]
        )
        await cancelActiveInferenceIfNeeded(for: conversationId)
        await resetStreamingStateIfNeeded(conversationId: conversationId)
    }

    func regenerateTitle(
        conversationId: UUID,
        force: Bool
    ) async -> ConversationTitleGenerator.RequestResult {
        guard let titleGenerator else { return .inFlight }
        var request = latestRequests[conversationId]
        request?.promptMode = .title
        return await titleGenerator.requestGeneration(
            conversationId: conversationId,
            request: request,
            force: force,
            waitForCompletion: true
        )
    }

    func startResponse(_ request: LocalMessageRequest) async throws {
        let enrichedRequest = enrichRequestIdentifiers(request)

        guard let model = enrichedRequest.model, model.isEmpty == false else {
            throw LocalMessageFacetError.missingModel
        }

        let history = try await messageRepo.orderedMessages(
            conversationId: enrichedRequest.conversationID,
            tailLimit: 200,
            includeLatestSummary: true
        )

        do {
            try await inferenceSessions.withActiveSession(
                capability: .llm
            ) { [weak self] state in
                guard let self else { return }
                try await self.startResponse(
                    request: enrichedRequest,
                    model: model,
                    sessionState: state,
                    history: history
                )
            }
        } catch {
            guard let mappedError = mapToLocalError(error) else {
                throw error
            }
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(enrichedRequest.conversationID.uuidString),
                    "error": .string(String(describing: mappedError))
                ]
            )
            await applyErrorState(
                conversationId: enrichedRequest.conversationID,
                message: mappedError.localizedDescription
            )
            throw mappedError
        }
    }

    deinit {
        sessionObservationTask?.cancel()
    }
}

private extension LocalMessageFacet {
    func startSessionObservation() async {
        guard sessionObservationTask == nil else { return }
        await observeSessionStateChanges()
    }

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
            baseline: now,
            origin: messageOrigin(for: request.promptMode)
        )

        for ignored in ignoredMessageIds {
            await eventEmitter.sendMessageIgnored(id: ignored)
        }

        guard createdMessages.isEmpty == false else {
            logger.debug(
                "Skipping ingest: all messages were duplicates",
                metadata: ["conversationId": .string(request.conversationID.uuidString)]
            )
            return false
        }

        await cancelActiveInferenceIfNeeded(for: request.conversationID)

        if conversationResult == .restored {
            if let snapshot = try await conversationRepo.snapshot(request.conversationID) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
            }
        }

        for dto in createdMessages {
            do {
                try await eventEmitter.sendMessageCreated(
                    dto,
                    conversationId: request.conversationID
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

        return true
    }

    func enrichRequestIdentifiers(_ request: LocalMessageRequest) -> LocalMessageRequest {
        var enriched = request
        if enriched.responseID == nil {
            enriched.responseID = idGenerator.next()
        }
        if enriched.requestID == nil {
            enriched.requestID = enriched.responseID
        }
        return enriched
    }

    func cancelActiveInferenceIfNeeded(for conversationId: UUID) async {
        guard let inference = activeInferences[conversationId] else {
            if await runtimeStore.hasActiveInference(for: conversationId) {
                logger.debug(
                    "Clearing orphaned inference before ingest",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                await runtimeStore.cancelInference(conversationId: conversationId)
            }
            return
        }

        let didCancel = await cancelInferenceOnProvider(
            conversationId: conversationId,
            inference: inference,
            reason: .userMessage
        )
        activeInferences.removeValue(forKey: conversationId)
        if didCancel == false {
            logger.info(
                "Cleared local inference after provider cancellation failed",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
        }
    }

    enum ConversationResult {
        case existing
        case created
        case restored
    }

    private func normalize(items: [ConversationInputItem]) -> [NormalizedItem] {
        items.map { payload in
            let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return NormalizedItem(
                id: payload.id,
                text: trimmed,
                kind: payload.kind,
                attachmentIDs: payload.attachmentIDs
            )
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
        baseline: Date,
        origin: MessageOrigin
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
                seq: MessageTimelineSequence.user.rawValue,
                isDeleted: false,
                role: .user,
                kind: message.kind,
                origin: origin,
                text: message.text,
                createdAt: timestamp,
                updatedAt: timestamp,
                attachmentIDs: message.attachmentIDs
            )
            try await messageRepo.upsert(snapshot)
            let storedSnapshot = try await messageRepo.getSnapshot(message.id) ?? snapshot
            created.append(MessageDTO(snapshot: storedSnapshot))
            offset += 0.001
        }

        return (created, ignored)
    }

    func messageOrigin(for promptMode: PromptMode) -> MessageOrigin {
        switch promptMode {
        case .voice:
            return .stt
        case .text, .title:
            return .text
        }
    }

    func startResponse(
        request: LocalMessageRequest,
        model: String,
        sessionState: SessionState,
        history: [MessageSnapshot]
    ) async throws {
        try validate(state: sessionState)

        var enrichedRequest = request
        enrichedRequest.session = sessionState
        let conversationId = enrichedRequest.conversationID

        guard let responseID = enrichedRequest.responseID else {
            logger.error(
                "Missing response identifier for inference",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            throw LocalMessageFacetError.missingModel
        }

        activeInferences[conversationId] = ActiveInference(
            responseID: responseID,
            sessionState: sessionState
        )
        defer { activeInferences.removeValue(forKey: conversationId) }

        await updateConversationState(
            conversationId: conversationId,
            state: .streaming
        )

        do {
            let historyWithImageContext = historyApplyingImageContextPolicy(history)
            let runtimeTools = await runtimeToolCatalog(for: enrichedRequest)
            await refreshStatefulSessionIfNeeded(
                conversationId: conversationId,
                runtimeTools: runtimeTools
            )
            let inferenceRequest = InferenceRequest(
                session: sessionState,
                conversationId: conversationId,
                model: model,
                params: enrichedRequest.params,
                requestID: enrichedRequest.requestID,
                responseID: enrichedRequest.responseID,
                replyToMessageID: enrichedRequest.replyTo ?? enrichedRequest.items.last?.id ?? enrichedRequest.requestID,
                history: historyWithImageContext,
                promptMode: enrichedRequest.promptMode,
                languageCode: enrichedRequest.languageCode,
                voiceGenderHint: enrichedRequest.voiceGenderHint,
                globalSystemPrompt: enrichedRequest.globalSystemPrompt,
                tools: runtimeTools,
                realtimeClientID: enrichedRequest.realtimeClientID,
                clientTools: enrichedRequest.clientTools
            )
            latestRequests[conversationId] = inferenceRequest
            let events = try await inferenceRunner.runEvents(inferenceRequest)
            await inferenceEventHandler.consume(
                events: events,
                request: inferenceRequest,
                responseId: responseID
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
                message: error.localizedDescription
            )
            throw error
        }
    }

    func refreshStatefulSessionIfNeeded(
        conversationId: UUID,
        runtimeTools: [ToolDefinitionDTO]
    ) async {
        guard let previousRequest = latestRequests[conversationId] else { return }
        guard previousRequest.tools != runtimeTools else { return }
        await runtimeStore.clearSessions(for: conversationId)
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

    }

    func runtimeToolCatalog(for request: LocalMessageRequest) async -> [ToolDefinitionDTO] {
        let hostUseTools = defaults.get(Bool.self, forKey: .useTools) ?? true
        let enabledLocalTools = defaults.get([String].self, forKey: .enabledLocalTools) ?? []
        let localTools = await toolCatalog.snapshot(enabledLocalTools)

        switch request.source {
        case .ui:
            guard hostUseTools else { return [] }
            return localTools.filter(\.enabled)
        case .realtime:
            let realtimeServerLocalTools = localTools.filter { !$0.is_device_only }
            return ClientHub.mergeToolCatalog(
                clientToolsEnabled: request.toolsEnabled,
                clientTools: request.tools,
                includeServerLocalTools: hostUseTools && request.useServerTools,
                serverLocalTools: realtimeServerLocalTools,
                mcpTools: []
            )
        }
    }

    func updateConversationState(conversationId: UUID, state: ConversationState) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: state
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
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
        if let appError = error as? AppError {
            switch appError.code {
            case .provider(.unavailable), .provider(.capabilityUnavailable):
                return .sessionUnavailable
            case .inference(.streamEndedEarly):
                return nil
            default:
                break
            }
        }
        return nil
    }

    private func applyErrorState(
        conversationId: UUID,
        message: String
    ) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: .error,
                lastErrorMessage: message
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
            }
            await eventEmitter.sendError(
                msg: message,
                ws: nil,
                conversationId: conversationId,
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

    private func observeSessionStateChanges() async {
        let stream = capabilitySessions.observe(.llm)
        for await state in stream {
            await handleSessionStateChanged(state)
        }
    }

    private func handleSessionStateChanged(_ state: SessionState) async {
        latestSessionState = state
    }

    private func cancelInferenceOnProvider(
        conversationId: UUID,
        inference: ActiveInference,
        reason: CancellationReason
    ) async -> Bool {
        logger.info(
            "Cancelling active inference",
            metadata: [
                "conversationId": .string(conversationId.uuidString),
                "responseId": .string(inference.responseID.uuidString),
                "reason": .string(reason.rawValue)
            ]
        )

        var didCancel = true
        do {
            try await inferenceSessions.cancelInference(
                InferenceCancellation(
                    sessionState: inference.sessionState,
                    conversationID: conversationId,
                    responseID: inference.responseID
                )
            )
        } catch {
            didCancel = false
            logger.warning(
                "Failed to cancel active inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "responseId": .string(inference.responseID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        await runtimeStore.cancelInference(conversationId: conversationId)
        return didCancel
    }

    private enum CancellationReason: String {
        case userMessage = "user_message"
    }

    private func historyApplyingImageContextPolicy(_ history: [MessageSnapshot]) -> [MessageSnapshot] {
        var trailingUserMessages: [MessageSnapshot] = []
        trailingUserMessages.reserveCapacity(history.count)

        for message in history.reversed() {
            guard message.role == .user else { break }
            guard message.kind == .chat else { continue }
            trailingUserMessages.append(message)
        }

        if trailingUserMessages.isEmpty {
            return history.map { snapshot in
                snapshot.withAttachmentIDs([])
            }
        }

        var attachmentPairs: [(messageID: UUID, attachmentID: UUID)] = []
        let orderedMessages = trailingUserMessages.reversed()
        for message in orderedMessages {
            for attachmentID in message.attachmentIDs {
                attachmentPairs.append((messageID: message.id, attachmentID: attachmentID))
            }
        }

        let keptPairs = attachmentPairs.suffix(10)
        var keptByMessageID: [UUID: [UUID]] = [:]
        keptByMessageID.reserveCapacity(trailingUserMessages.count)
        for pair in keptPairs {
            keptByMessageID[pair.messageID, default: []].append(pair.attachmentID)
        }

        return history.map { snapshot in
            snapshot.withAttachmentIDs(keptByMessageID[snapshot.id] ?? [])
        }
    }

    private func resetStreamingStateIfNeeded(conversationId: UUID) async {
        do {
            guard let snapshot = try await conversationRepo.snapshot(conversationId),
                  snapshot.state == .streaming else { return }
            await updateConversationState(conversationId: conversationId, state: .idle)
        } catch {
            logger.error(
                "Failed to reset streaming state after cancel",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}

private extension MessageSnapshot {
    func withAttachmentIDs(_ attachmentIDs: [UUID]) -> MessageSnapshot {
        MessageSnapshot(
            id: id,
            conversationId: conversationId,
            seq: seq,
            isDeleted: isDeleted,
            role: role,
            kind: kind,
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt,
            attachmentIDs: attachmentIDs
        )
    }
}

enum LocalMessageFacetError: LocalizedError, Equatable, Sendable {
    case serverBackedProvider(kind: ProviderKind)
    case missingModel
    case sessionUnavailable
    case sessionNotConnected(SessionPhase)
    case missingMessageText
    case messageNotFound
    case invalidRole
    case messageOutOfConversation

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
        case .missingMessageText:
            return "Message text is required."
        case .messageNotFound:
            return "Message not found."
        case .invalidRole:
            return "Only user messages can be edited."
        case .messageOutOfConversation:
            return "Message does not belong to the active conversation."
        }
    }
}
