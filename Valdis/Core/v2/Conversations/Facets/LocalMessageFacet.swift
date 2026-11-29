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
    private let loadInferenceHistory: @Sendable (UUID) async throws -> [MessageSnapshot]
    private let inferenceRunner: InferenceRunning
    let promptContext: StatelessPromptContext?
    let toolExecution: ConversationToolExecution
    let inferenceEventHandler: any InferenceResponseLifecycleHandling
    private let eventEmitter: any RealtimeEventEmitting
    private let runtimeStore: ConversationRuntimeStore
    let dateProvider: DateProvider
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient
    let idGenerator: IdGenerator
    private let titleGenerator: ConversationTitleGenerator?
    private let toolCatalog: ClientToolCatalogClient
    private let mcpToolCatalog: MCPToolCatalogClient
    private let defaults: any DefaultsService
    private var activeInferences: [UUID: ActiveInference] = [:]
    private var latestSessionState: SessionState?
    private var sessionObservationTask: Task<Void, Never>?
    private var latestRequests: [UUID: InferenceRequest] = [:]

    private struct Admission {
        enum Turn: Equatable { case waitingForSession, runningHttp, runningApple(Task<Void, Error>), stopped }
        var turns: [UInt64: Turn] = [:]
        var expectedProviders: [UInt64: ProviderSnapshot] = [:]
        var httpStreamingOwner: UInt64?
        var appleStreamingOwners: Set<UInt64> = []

        mutating func stopWaitingTurns(before limit: UInt64 = .max, matching provider: ProviderSnapshot? = nil) {
            for (id, turn) in turns where id < limit && turn == .waitingForSession {
                if provider == nil || expectedProviders[id] == nil || expectedProviders[id] == provider { turns[id] = .stopped }
            }
        }

        mutating func stop() {
            appleStreamingOwners.removeAll()
            stopWaitingTurns()
            for (id, turn) in turns {
                if case let .runningApple(task) = turn {
                    turns[id] = .stopped
                    task.cancel()
                }
            }
        }

        var writers = 0
        var deletion: Task<Void, Error>?
        var stopRequestedDuringDeletion = false
        var drained: CheckedContinuation<Void, Never>?
    }
    private var admissions: [UUID: Admission] = [:]
    private var nextAdmission: UInt64 = 0

    private struct ActiveInference {
        var admission: UInt64
        var responseID: UUID
        var sessionState: SessionState
        var session: LlmSession
    }

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceRunner: InferenceRunning,
        inferenceEventHandler: (any InferenceResponseLifecycleHandling)? = nil,
        promptContext: StatelessPromptContext? = nil,
        toolExecution: ConversationToolExecution = .init(executor: .noop, broker: nil, tracker: nil),
        eventEmitter: any RealtimeEventEmitting,
        runtimeStore: ConversationRuntimeStore,
        dateProvider: DateProvider,
        logger: Logger = Logger(label: "Conversations.LocalMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        idGenerator: IdGenerator = .live,
        titleGenerator: ConversationTitleGenerator? = nil,
        toolCatalog: ClientToolCatalogClient = .live(),
        mcpToolCatalog: MCPToolCatalogClient = .noop,
        defaults: any DefaultsService = UserDefaultsService(),
        loadInferenceHistory: (@Sendable (UUID) async throws -> [MessageSnapshot])? = nil
    ) {
        self.promptContext = promptContext
        self.toolExecution = toolExecution
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.loadInferenceHistory = loadInferenceHistory ?? { id in
            try await messageRepo.orderedMessages(conversationId: id, tailLimit: 200, includeLatestSummary: true)
        }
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
        self.mcpToolCatalog = mcpToolCatalog
        self.defaults = defaults
        self.inferenceEventHandler = inferenceEventHandler ?? InferenceResponseLifecycleHandler(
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
        mcpToolCatalog: MCPToolCatalogClient = .noop,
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
            mcpToolCatalog: mcpToolCatalog,
            defaults: defaults
        )
    }

    func submit(_ request: LocalMessageRequest) async throws {
        try await startResponse(request, ingestFirst: true)
    }

    func edit(_ request: LocalMessageEditRequest) async throws {
        let trimmedText = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAttachments = request.attachmentIDs?.isEmpty == false
        guard trimmedText.isEmpty == false || hasAttachments else {
            throw AppError(code: .inference(.invalidRequest))
        }

        if request.expectedProvider != nil {
            let commit = InferenceSessionResultBox<Void>()
            do {
                try await inferenceSessions.withSession(.llm) { _, state in
                    await commit.run { try await self.commitEdit(request, trimmedText: trimmedText, sessionState: state) }
                }
            } catch {
                throw AppError.llmProviderUnavailable(capability: .llm)
            }
            try await commit.resolve(capability: .llm)
        } else {
            try await commitEdit(request, trimmedText: trimmedText)
        }
    }

    private func commitEdit(_ request: LocalMessageEditRequest, trimmedText: String, sessionState: SessionState? = nil) async throws {
        let id = request.conversationID
        try requireAdmission(for: id)
        if let expected = request.expectedProvider {
            guard sessionState?.capability == .llm, sessionState?.phase == .connected,
                  sessionState?.provider == expected, !expected.conversationAuthority.isServerBacked,
                  activeInferences[id].map({ $0.sessionState.provider == expected }) != false else {
                throw AppError.llmProviderUnavailable(capability: .llm)
            }
        }
        admissions[id, default: Admission()].writers += 1
        defer { finishWrite(for: id) }

        // A bound edit can cancel only an inference owned by the lease checked above.
        if request.expectedProvider == nil || activeInferences[id] != nil {
            await cancelActiveInferenceIfNeeded(for: id, reason: .historyEdit)
        }

        let now = dateProvider.now()
        guard let snapshot = try await messageRepo.snapshot(request.messageID) else {
            throw AppError(code: .inference(.targetMessageNotFound))
        }
        guard snapshot.conversationId == request.conversationID else {
            throw AppError(code: .inference(.messageConversationMismatch))
        }
        guard snapshot.role == .user else {
            throw AppError(code: .inference(.invalidMessageOperation))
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
            throw AppError(code: .inference(.targetMessageNotFound))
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
        if admissions[conversationId]?.deletion != nil {
            // Deletion owns cancellation; only a surviving conversation needs Stop's idle update.
            admissions[conversationId]?.stopRequestedDuringDeletion = true
            return
        }
        admissions[conversationId, default: Admission()].writers += 1
        defer { finishWrite(for: conversationId) }
        admissions[conversationId]?.stop()
        if let previous = activeInferences[conversationId], previous.sessionState.provider?.kind == .http,
           admissions[conversationId]?.turns[previous.admission] == .stopped {
            // Stop owns idle when the waiting replacement has already revoked its predecessor.
            if await previous.session.supersedeHttpTurns(for: conversationId, responseID: previous.responseID) == nil {
                await resetStreamingStateIfNeeded(conversationId: conversationId, stateOnly: true, supersededAdmission: previous.admission)
            }
            return
        }
        let sessionPublishesTerminal = activeInferences[conversationId]?.sessionState.provider?.kind == .http
        await cancelActiveInferenceIfNeeded(for: conversationId)
        if !sessionPublishesTerminal {
            await resetStreamingStateIfNeeded(conversationId: conversationId, stateOnly: true)
        }
    }

    func withConversationDeletion(_ id: UUID, delete: @escaping @Sendable () async throws -> Void) async throws {
        if let deletion = admissions[id]?.deletion { return try await deletion.value }
        let revokedHttpStreaming = admissions[id]?.httpStreamingOwner != nil
        let revokedAppleStreaming = admissions[id]?.appleStreamingOwners.isEmpty == false
        let deletion = Task<Void, Error> { () async throws -> Void in
            defer { admissions[id] = nil }
            let httpSession = activeInferences[id].flatMap { $0.sessionState.provider?.kind == .http ? $0.session : nil }
            await httpSession?.discardHttpTurns(for: id)
            await runtimeStore.clearRuntime(conversationId: id)
            // Drain work that can still write, not a request waiting to acquire its connection.
            if let writers = admissions[id]?.writers, writers > 0 {
                await withCheckedContinuation { admissions[id]?.drained = $0 }
            }
            do {
                try await delete()
            } catch {
                let stopRequested = admissions[id]?.stopRequestedDuringDeletion == true
                if httpSession != nil || revokedHttpStreaming || revokedAppleStreaming || stopRequested {
                    await resetStreamingStateIfNeeded(conversationId: id, stateOnly: stopRequested)
                }
                throw error
            }
        }
        admissions[id, default: Admission()].deletion = deletion
        admissions[id]?.stop()
        admissions[id]?.turns.removeAll()
        admissions[id]?.httpStreamingOwner = nil
        try await deletion.value
    }

    private func requireAdmission(for id: UUID) throws {
        if admissions[id]?.deletion != nil { throw AppError(code: .inference(.conversationBeingDeleted)) }
    }

    private func finishWrite(for id: UUID) {
        admissions[id]?.writers -= 1
        if admissions[id]?.writers == 0 {
            admissions[id]?.drained?.resume()
            admissions[id]?.drained = nil
            removeIdleAdmission(for: id)
        }
    }

    private func removeIdleAdmission(for id: UUID) {
        if let entry = admissions[id], entry.deletion == nil, entry.turns.isEmpty, entry.writers == 0 {
            admissions[id] = nil
        }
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
        try await startResponse(request, ingestFirst: false)
    }

    private func startResponse(_ request: LocalMessageRequest, ingestFirst: Bool) async throws {
        let id = request.conversationID
        try requireAdmission(for: id)
        let admission = nextAdmission
        nextAdmission += 1
        admissions[id, default: Admission()].turns[admission] = .waitingForSession
        let provider = request.expectedProvider ?? request.session?.provider
        admissions[id]?.expectedProviders[admission] = provider
        defer {
            admissions[id]?.expectedProviders[admission] = nil
            if admissions[id]?.httpStreamingOwner == admission { admissions[id]?.httpStreamingOwner = nil }
            admissions[id]?.turns[admission] = nil
            removeIdleAdmission(for: id)
        }
        if ingestFirst {
            guard try await ingestMessages(request, admission: admission) else { return }
        }
        let enrichedRequest = enrichRequestIdentifiers(request)

        guard let model = enrichedRequest.model, model.isEmpty == false else {
            throw AppError(code: .inference(.modelSelectionMissing))
        }
        guard let turn = admissions[id]?.turns[admission] else { throw CancellationError() }
        guard turn == .waitingForSession else { return }
        // A matching active lease identifies whose tool results must be revoked before the next acquisition.
        let canReplace = !request.isProviderBound || (activeInferences[id].map { request.matchesProvider($0.sessionState.provider) } == true)
        let publication: Task<Void, Never>?
        if canReplace, let previous = replaceEarlierTurns(for: id, admission: admission, matching: provider) {
            publication = await previous.session.supersedeHttpTurns(for: id, responseID: previous.responseID)
            guard let turn = admissions[id]?.turns[admission] else { throw CancellationError() }
            guard turn == .waitingForSession else { return }
        } else {
            publication = nil
        }

        do {
            try await inferenceSessions.withSession(.llm) { [weak self] session, state in
                guard let self else { return }
                try await self.startResponse(
                    request: enrichedRequest,
                    model: model,
                    session: session,
                    sessionState: state,
                    admission: admission,
                    ingestFirst: ingestFirst
                )
            }
        } catch {
            // Acquisition can fail before the new turn ever enters the session's publication queue.
            if let publication { await publication.value }
            guard let turn = admissions[id]?.turns[admission] else { throw CancellationError() }
            if turn == .stopped { return }
            if error is CancellationError, turn == .runningHttp, admissions[id]?.httpStreamingOwner == admission {
                await resetStreamingStateIfNeeded(conversationId: id, httpStreamingOwner: admission)
            }
            if let handled = error as? HandledConversationStateError {
                throw handled.appError
            }
            // Only the replacement that inherited streaming may publish an acquisition failure.
            if request.isProviderBound, admissions[id]?.httpStreamingOwner != admission { throw error }
            guard let appError = appErrorForConversationState(from: error) else { throw error }
            logger.error(
                "Failed to start local inference",
                metadata: [
                    "conversationId": .string(enrichedRequest.conversationID.uuidString),
                    "error": .string(String(describing: appError))
                ]
            )
            await applyErrorState(
                conversationId: enrichedRequest.conversationID,
                appError: appError
            )
            throw appError
        }
    }

    private func replaceEarlierTurns(for id: UUID, admission: UInt64, matching provider: ProviderSnapshot?) -> ActiveInference? {
        admissions[id]?.stopWaitingTurns(before: admission, matching: provider)
        if let owner = admissions[id]?.httpStreamingOwner, owner < admission,
           provider == nil || admissions[id]?.expectedProviders[owner] == nil || admissions[id]?.expectedProviders[owner] == provider {
            admissions[id]?.httpStreamingOwner = admission
        }
        guard let previous = activeInferences[id], previous.admission < admission,
              previous.sessionState.provider?.kind == .http, admissions[id]?.turns[previous.admission] != .stopped else { return nil }
        admissions[id]?.turns[previous.admission] = .stopped
        return previous
    }

    deinit {
        sessionObservationTask?.cancel()
    }
}

extension LocalMessageFacet {
    func prepareInferenceRequest(_ request: InferenceRequest, source: LocalMessageRequest, httpAdmission: UInt64? = nil, appleAdmission: UInt64? = nil) async throws -> InferenceRequest {
        try Task.checkCancellation()
        let conversationID = request.conversationId
        guard admissions[conversationID]?.deletion == nil else { throw CancellationError() }
        if let httpAdmission {
            guard admissions[conversationID]?.turns[httpAdmission] == .runningHttp else { throw CancellationError() }
            admissions[conversationID]?.httpStreamingOwner = httpAdmission
        }
        if let appleAdmission {
            admissions[conversationID]?.appleStreamingOwners.insert(appleAdmission)
        } else {
            // A different provider now owns the conversation's streaming state.
            admissions[conversationID]?.appleStreamingOwners.removeAll()
        }
        await updateConversationState(conversationId: conversationID, state: .streaming)
        try Task.checkCancellation()
        var prepared = request
        let history: [MessageSnapshot]
        do {
            history = try await loadInferenceHistory(conversationID)
        } catch {
            guard !(error is CancellationError || error is AppError) else { throw error }
            try Task.checkCancellation()
            throw AppError(code: .storage(.historyLoadFailed), underlying: AppError.from(error).underlying)
        }
        prepared.history = historyApplyingImageContextPolicy(history)
        try Task.checkCancellation()
        prepared.tools = await runtimeToolCatalog(for: source)
        try Task.checkCancellation()
        await refreshStatefulSessionIfNeeded(conversationId: conversationID, runtimeTools: prepared.tools)
        try Task.checkCancellation()
        latestRequests[conversationID] = prepared
        return prepared
    }
}

private extension LocalMessageFacet {
    func startSessionObservation() async {
        guard sessionObservationTask == nil else { return }
        await observeSessionStateChanges()
    }

    @discardableResult
    func ingestMessages(_ request: LocalMessageRequest, admission: UInt64? = nil) async throws -> Bool {
        let id = request.conversationID
        try requireAdmission(for: id)
        admissions[id, default: Admission()].writers += 1
        defer { finishWrite(for: id) }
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

        let canCancelActive = admission.map { admissions[id]?.turns[$0] == .waitingForSession } ?? true
        // Bound submits cancel only after acquisition; ingest alone can address the observed lease directly.
        if canCancelActive, admission == nil || !request.isProviderBound {
            await cancelActiveInferenceIfNeeded(for: id, request: request)
        }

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

    private func cancelActiveInferenceIfNeeded(for conversationId: UUID, reason: CancellationReason = .userMessage, request: LocalMessageRequest? = nil) async {
        let inference = activeInferences[conversationId]
        if let request, request.isProviderBound {
            guard let inference, request.matchesProvider(inference.sessionState.provider) else { return }
        }
        guard let inference else {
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
            reason: reason
        )
        if inference.sessionState.provider?.kind != .http, activeInferences[conversationId]?.responseID == inference.responseID {
            activeInferences.removeValue(forKey: conversationId)
        }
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
        session: LlmSession,
        sessionState: SessionState,
        admission: UInt64,
        ingestFirst: Bool
    ) async throws {
        guard let turn = admissions[request.conversationID]?.turns[admission] else { throw CancellationError() }
        guard turn == .waitingForSession else { return }
        if request.isProviderBound, !request.matchesProvider(sessionState.provider) {
            throw AppError.llmProviderUnavailable(capability: .llm)
        }
        try validate(state: sessionState)
        if request.isProviderBound {
            let id = request.conversationID
            if let active = activeInferences[id], !request.matchesProvider(active.sessionState.provider) {
                throw AppError.llmProviderUnavailable(capability: .llm)
            }
            if let previous = replaceEarlierTurns(for: id, admission: admission, matching: sessionState.provider) {
                _ = await previous.session.supersedeHttpTurns(for: id, responseID: previous.responseID)
            } else if ingestFirst, let active = activeInferences[id], active.sessionState.provider?.kind == .apple {
                _ = await cancelInferenceOnProvider(conversationId: id, inference: active, reason: .userMessage)
            }
            guard let current = admissions[id]?.turns[admission] else { throw CancellationError() }
            guard current == .waitingForSession else { return }
        }
        admissions[request.conversationID]?.writers += 1
        defer { finishWrite(for: request.conversationID) }

        var enrichedRequest = request
        enrichedRequest.session = sessionState
        let conversationId = enrichedRequest.conversationID

        guard let responseID = enrichedRequest.responseID else {
            logger.error(
                "Missing response identifier for inference",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init(["source": "LocalMessageFacet.startResponse", "reason": "Missing responseID"])
            )
        }

        activeInferences[conversationId] = ActiveInference(
            admission: admission,
            responseID: responseID,
            sessionState: sessionState,
            session: session
        )
        defer {
            if activeInferences[conversationId]?.admission == admission {
                activeInferences.removeValue(forKey: conversationId)
            }
        }

        do {
            let inferenceRequest = InferenceRequest(
                session: sessionState,
                conversationId: conversationId,
                model: model,
                params: enrichedRequest.params,
                requestID: enrichedRequest.requestID,
                responseID: enrichedRequest.responseID,
                replyToMessageID: enrichedRequest.replyTo ?? enrichedRequest.items.last?.id ?? enrichedRequest.requestID,
                promptMode: enrichedRequest.promptMode,
                languageCode: enrichedRequest.languageCode,
                voiceGenderHint: enrichedRequest.voiceGenderHint,
                globalSystemPrompt: enrichedRequest.globalSystemPrompt,
                realtimeClientID: enrichedRequest.realtimeClientID,
                clientTools: enrichedRequest.clientTools
            )
            switch sessionState.provider?.kind {
            case .http:
                admissions[conversationId]?.turns[admission] = .runningHttp
                try await runHttpTurn(for: inferenceRequest, source: enrichedRequest, responseID: responseID, session: session, admission: admission)
            case .apple:
                let task = Task {
                    let prepared = try await prepareInferenceRequest(inferenceRequest, source: enrichedRequest, appleAdmission: admission)
                    try await inferenceRunner.run(prepared, lifecycleHandler: inferenceEventHandler)
                }
                admissions[conversationId]?.turns[admission] = .runningApple(task)
                defer { admissions[conversationId]?.appleStreamingOwners.remove(admission) }
                try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            default:
                throw AppError(code: .provider(.capabilityUnavailable))
            }
        } catch {
            if admissions[conversationId]?.turns[admission] == .stopped { return }
            if request.isProviderBound, activeInferences[conversationId]?.admission != admission { throw error }
            guard let appError = appErrorForConversationState(from: error) else { throw error }
            logger.error(
                "Inference runner failed",
                metadata: [
                    "conversationId": .string(enrichedRequest.conversationID.uuidString),
                    "error": .string(String(describing: appError))
                ]
            )
            await applyErrorState(
                conversationId: enrichedRequest.conversationID,
                appError: appError
            )
            throw HandledConversationStateError(appError: appError)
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
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        }

        guard let sessionProvider = state.provider else {
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        }

        if sessionProvider.conversationAuthority.isServerBacked {
            throw AppError(
                code: .provider(.misconfigured),
                details: AppErrorDetails(["provider_kind": sessionProvider.kind.rawValue])
            )
        }

        guard state.phase == .connected else {
            throw AppError.localLlmSessionNotConnected(
                capability: .llm,
                phase: state.phase
            )
        }

    }

    func runtimeToolCatalog(for request: LocalMessageRequest) async -> [ToolDefinitionDTO] {
        let enabledLocalTools = defaults.get([String].self, forKey: .enabledLocalTools) ?? []
        let webSearchEnabled = defaults.get(Bool.self, forKey: .webSearchEnabled) ?? false
        let localTools = await toolCatalog.snapshot(enabledLocalTools, webSearchEnabled)

        switch request.source {
        case .ui:
            return localTools.filter(\.enabled) + (await mcpToolCatalog.advertisedTools())
        case .realtime:
            let realtimeServerLocalTools = localTools.filter { !$0.is_device_only }
            return ClientHub.mergeToolCatalog(
                clientTools: request.tools,
                includeServerLocalTools: request.useServerTools,
                serverLocalTools: realtimeServerLocalTools,
                mcpTools: request.useServerTools ? await mcpToolCatalog.advertisedTools() : []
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

    func appErrorForConversationState(from error: Error) -> AppError? {
        guard let appError = error as? AppError else { return nil }
        guard appError.code != .inference(.streamEndedEarly) else { return nil }
        return appError
    }

    private func applyErrorState(
        conversationId: UUID,
        appError: AppError
    ) async {
        do {
            try await conversationRepo.updateState(
                conversationId: conversationId,
                state: .error,
                lastErrorMessage: appError.userFacingMessage,
                lastAppErrorCode: appError.code
            )
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
            }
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
            if inference.sessionState.provider?.kind == .http {
                try await inference.session.cancelResponse(
                    .init(conversationID: conversationId, responseID: inference.responseID),
                    waitForPublication: reason == .historyEdit
                )
                return true
            }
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

        await runtimeStore.cancelInference(conversationId: conversationId, responseID: inference.responseID)
        return didCancel
    }

    private enum CancellationReason: String {
        case userMessage = "user_message"
        case historyEdit = "history_edit"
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

    private func resetStreamingStateIfNeeded(conversationId: UUID, stateOnly: Bool = false, supersededAdmission: UInt64? = nil, httpStreamingOwner: UInt64? = nil) async {
        if let httpStreamingOwner, admissions[conversationId]?.httpStreamingOwner != httpStreamingOwner { return }
        if let active = activeInferences[conversationId], active.admission != supersededAdmission { return }
        if supersededAdmission != nil, admissions[conversationId]?.turns.values.contains(.waitingForSession) == true { return }
        do {
            if let snapshot = try await conversationRepo.resetStreamingState(conversationId: conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot), stateOnly: stateOnly)
            }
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

private extension LocalMessageRequest {
    var isProviderBound: Bool { expectedProvider != nil || session != nil }

    func matchesProvider(_ provider: ProviderSnapshot?) -> Bool {
        (expectedProvider ?? session?.provider) == provider
    }
}

private struct HandledConversationStateError: Error, Sendable {
    let appError: AppError
}
