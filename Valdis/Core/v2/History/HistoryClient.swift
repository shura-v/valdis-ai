import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

enum HistoryObservationEvent: Equatable, Sendable {
    case willHydrate
    case didHydrate
    case event(HistorySyncEvent)
    case failed(HistorySyncError)
    case completed
}

struct HistoryClient: Sendable {
    var syncConversation: @Sendable (_ conversationID: UUID) async -> Void
    var observeConversation: @Sendable (_ conversationID: UUID) -> AsyncStream<HistoryObservationEvent>
    var waitUntilSyncFinished: @Sendable (_ conversationID: UUID) async throws -> Void
}

extension HistoryClient {
    static let unimplemented = Self(
        syncConversation: { _ in
            XCTFail("HistoryClient.syncConversation is unimplemented")
        },
        observeConversation: { _ in
            AsyncStream { continuation in
                XCTFail("HistoryClient.observeConversation is unimplemented")
                continuation.finish()
            }
        },
        waitUntilSyncFinished: { _ in
            XCTFail("HistoryClient.waitUntilSyncFinished is unimplemented")
        }
    )

    static let noop = Self(
        syncConversation: { _ in },
        observeConversation: { _ in AsyncStream { $0.finish() } },
        waitUntilSyncFinished: { _ in }
    )

    static func live(
        logger: Logger = Logger(label: "HistoryClient")
    ) -> Self {
        let dependencies = LiveDependencies()
        let actor = HistoryClientActor(
            logger: logger,
            capabilitySessions: dependencies.capabilitySessions,
            historyState: dependencies.historySyncStateClient,
            conversations: dependencies.storageClient.conversations,
            messages: dependencies.messages,
            tempHistory: dependencies.storageClient.tempHistory,
            realtime: dependencies.chatRealtime,
            sessionPolicy: dependencies.sessionPolicy,
            uuid: dependencies.uuid
        )
        return Self(
            syncConversation: { conversationID in
                await actor.syncConversation(conversationID)
            },
            observeConversation: { conversationID in
                AsyncStream { continuation in
                    Task { await actor.startObservation(conversationID: conversationID, continuation: continuation) }
                }
            },
            waitUntilSyncFinished: { conversationID in
                try await actor.waitUntilSyncFinished(for: conversationID)
            }
        )
    }
}

private enum HistoryClientKey: DependencyKey {
    static var liveValue: HistoryClient { .live() }
    static let testValue: HistoryClient = .noop
    static let previewValue: HistoryClient = .live()
}

extension DependencyValues {
    var history: HistoryClient {
        get { self[HistoryClientKey.self] }
        set { self[HistoryClientKey.self] = newValue }
    }
}

private struct LiveDependencies {
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.historySyncStateClient) var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.storageClient) var storageClient: StorageClient
    @Dependency(\.messages) var messages: MessagesClient
    @Dependency(\.chatRealtime) var chatRealtime: ChatRealtimeClient
    @Dependency(\.sessionPolicy) var sessionPolicy: SessionPolicy
    @Dependency(\.uuid) var uuid: IdGenerator
}

private actor HistoryClientActor {
    private struct Observation {
        var continuation: AsyncStream<HistoryObservationEvent>.Continuation
        var task: Task<Void, Never>?
        var barrierTask: Task<Void, Never>?
        var coordinator: HistorySyncCoordinator
        var eventContinuation: AsyncStream<HistorySyncEvent>.Continuation
    }

    private struct ProviderFingerprint: Equatable {
        var providerID: UUID
        var baseURL: String

        init(snapshot: ProviderSnapshot) {
            providerID = snapshot.id
            baseURL = Self.normalize(snapshot.baseURL)
        }

        private static func normalize(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while value.hasSuffix("/") {
                value.removeLast()
            }
            return value
        }
    }

    enum SyncError: Swift.Error, Equatable, Sendable {
        case connectionUnavailable
        case requestFailed(message: String, details: [String: String])
        case unexpectedAcknowledgement
    }

    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let historyState: any HistorySyncStateClientType
    private let conversations: StorageConversationsClient
    private let messages: MessagesClient
    private let tempHistory: StorageTempHistoryClient
    private let realtime: ChatRealtimeClient
    private let sessionPolicy: SessionPolicy
    private let uuid: IdGenerator
    private var observations: [UUID: Observation] = [:]
    private var inflightConversations: Set<UUID> = []
    private var inflightSyncTasks: [UUID: Task<HistorySyncResponseEvent, Swift.Error>] = [:]
    private var syncWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var lastProviderSnapshot: ProviderSnapshot?
    private var lastProviderFingerprint: ProviderFingerprint?

    init(
        logger: Logger,
        capabilitySessions: CapabilitySessionsClient,
        historyState: any HistorySyncStateClientType,
        conversations: StorageConversationsClient,
        messages: MessagesClient,
        tempHistory: StorageTempHistoryClient,
        realtime: ChatRealtimeClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) {
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.historyState = historyState
        self.conversations = conversations
        self.messages = messages
        self.tempHistory = tempHistory
        self.realtime = realtime
        self.sessionPolicy = sessionPolicy
        self.uuid = uuid
    }

    func syncConversation(_ conversationID: UUID) async {
        guard Task.isCancelled == false else { return }

        let metadata = baseMetadata(conversationID: conversationID)
        logger.debug("history_sync_requested", metadata: metadata)

        guard inflightConversations.insert(conversationID).inserted else {
            logger.debug("history_sync_ignored_inflight", metadata: metadata)
            return
        }
        defer {
            inflightConversations.remove(conversationID)
            if inflightSyncTasks[conversationID] == nil {
                finishSync(for: conversationID)
            }
        }

        guard let state = await resolveActiveHistoryState(conversationID: conversationID) else {
            return
        }

        await ensureFingerprint(for: state.provider, conversationID: conversationID)

        await capabilitySessions.withHistorySession { session in
            guard Task.isCancelled == false else { return }
            guard session.mode != .noop else {
                self.logger.debug(
                    "history_sync_skipped_session_noop",
                    metadata: self.providerMetadata(conversationID: conversationID, provider: state.provider)
                )
                return
            }

            await self.performSync(
                conversationID: conversationID,
                provider: state.provider
            )
        }
    }

}

private extension HistoryClientActor {
    func startObservation(
        conversationID: UUID,
        continuation: AsyncStream<HistoryObservationEvent>.Continuation
    ) async {
        await stopObservation(conversationID: conversationID)

        let coordinator = HistorySyncCoordinator(logger: logger)
        let (eventStream, eventContinuation) = AsyncStream.makeStream(
            of: HistorySyncEvent.self,
            bufferingPolicy: .unbounded
        )

        observations[conversationID] = Observation(
            continuation: continuation,
            task: nil,
            barrierTask: nil,
            coordinator: coordinator,
            eventContinuation: eventContinuation
        )

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.observeLoop(
                conversationID: conversationID,
                coordinator: coordinator,
                eventStream: eventStream
            )
        }

        updateObservation(conversationID: conversationID) { $0.task = task }

        continuation.onTermination = { [weak self] _ in
            Task {
                await self?.stopObservation(
                    conversationID: conversationID,
                    cancelTask: true,
                    cancelBarrierTask: true,
                    emitCompletion: false
                )
            }
        }
    }

    func stopObservation(
        conversationID: UUID,
        cancelTask: Bool = true,
        cancelBarrierTask: Bool = true,
        emitCompletion: Bool = true
    ) async {
        guard let observation = observations.removeValue(forKey: conversationID) else { return }

        if cancelTask {
            observation.task?.cancel()
        }

        if cancelBarrierTask {
            observation.barrierTask?.cancel()
        }

        observation.eventContinuation.finish()

        if emitCompletion {
            observation.continuation.yield(.completed)
        }
        observation.continuation.finish()

        await observation.coordinator.stop()
    }

    func resolveActiveHistoryState(conversationID: UUID) async -> SessionState? {
        guard Task.isCancelled == false else { return nil }

        guard let state = await capabilitySessions.current(.history) else {
            logger.debug(
                "history_sync_skipped_missing_state",
                metadata: baseMetadata(conversationID: conversationID)
            )
            await clearFingerprintIfNeeded(reason: "missing_state", conversationID: conversationID)
            return nil
        }

        if state.phase == .noop {
            logger.debug(
                "history_sync_skipped_phase_noop",
                metadata: baseMetadata(conversationID: conversationID)
            )
            await clearFingerprintIfNeeded(reason: "phase_noop", conversationID: conversationID)
            return nil
        }

        guard state.phase == .connected else {
            var metadata = providerMetadata(conversationID: conversationID, provider: state.provider)
            metadata["phase"] = .string(state.phase.rawValue)
            logger.debug("history_sync_skipped_unready_session", metadata: metadata)
            return nil
        }

        return state
    }

    func ensureFingerprint(for provider: ProviderSnapshot?, conversationID: UUID) async {
        guard let provider else {
            await clearFingerprintIfNeeded(reason: "missing_provider", conversationID: conversationID)
            return
        }
        guard Task.isCancelled == false else { return }
        let fingerprint = ProviderFingerprint(snapshot: provider)
        if let current = lastProviderSnapshot {
            let isSameProvider = current.id == provider.id
            let isSameEndpoint = lastProviderFingerprint == fingerprint
            guard isSameProvider && isSameEndpoint else {
                do {
                    try await historyState.resetState()
                    logger.info(
                        "history_sync_cursor_reset",
                        metadata: providerMetadata(conversationID: conversationID, provider: provider)
                    )
                } catch {
                    var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                    metadata["error"] = .string(String(describing: error))
                    logger.error("history_sync_cursor_reset_failed", metadata: metadata)
                }
                lastProviderSnapshot = provider
                lastProviderFingerprint = fingerprint
                return
            }
            lastProviderSnapshot = provider
            lastProviderFingerprint = fingerprint
        } else {
            lastProviderSnapshot = provider
            lastProviderFingerprint = fingerprint
        }
    }

    func clearFingerprintIfNeeded(reason: String, conversationID: UUID) async {
        guard Task.isCancelled == false else { return }
        guard lastProviderSnapshot != nil else { return }
        lastProviderSnapshot = nil
        lastProviderFingerprint = nil
        do {
            try await historyState.resetState()
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["reason"] = .string(reason)
            logger.info("history_sync_cursor_cleared", metadata: metadata)
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["reason"] = .string(reason)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_cursor_clear_failed", metadata: metadata)
        }
    }

    func performSync(conversationID: UUID, provider: ProviderSnapshot?) async {
        guard Task.isCancelled == false else { return }

        let cursor = await historyState.loadCursor(for: conversationID)

        do {
            let response = try await withTaskCancellationHandler {
                try await self.requestSyncResponse(
                    conversationID: conversationID,
                    cursor: cursor
                )
            } onCancel: {
                Task { await self.cancelSync(conversationID: conversationID) }
            }

            await apply(
                response: response,
                conversationID: conversationID,
                provider: provider
            )
            finishSync(for: conversationID)
        } catch is CancellationError {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["reason"] = .string("cancelled")
            logger.debug("history_sync_cancelled", metadata: metadata)
        } catch let error as SyncError {
            finishSync(for: conversationID)
            logDispatchError(
                error,
                conversationID: conversationID,
                provider: provider
            )
        } catch {
            finishSync(for: conversationID)
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_failed", metadata: metadata)
        }
    }

    func cancelSync(conversationID: UUID) {
        if let task = inflightSyncTasks.removeValue(forKey: conversationID) {
            task.cancel()
        }
        finishSync(for: conversationID)
    }

    func waitUntilSyncFinished(for conversationID: UUID) async throws {
        await wait(for: conversationID)
        try Task.checkCancellation()
    }

    func apply(
        response: HistorySyncResponseEvent,
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) async {
        guard Task.isCancelled == false else { return }

        if let observation = observations[conversationID] {
            do {
                try await observation.coordinator.performDurableOperation { [self, eventContinuation = observation.eventContinuation] in
                    await self.applyResponse(
                        response: response,
                        conversationID: conversationID,
                        provider: provider,
                        eventContinuation: eventContinuation
                    )
                }
            } catch is CancellationError {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["reason"] = .string("cancelled")
                logger.debug("history_sync_apply_cancelled", metadata: metadata)
            } catch {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["error"] = .string(String(describing: error))
                logger.error("history_sync_apply_failed", metadata: metadata)
            }
            return
        }

        await applyResponse(
            response: response,
            conversationID: conversationID,
            provider: provider,
            eventContinuation: nil
        )
    }

    func observeLoop(
        conversationID: UUID,
        coordinator: HistorySyncCoordinator,
        eventStream: AsyncStream<HistorySyncEvent>
    ) async {
        guard Task.isCancelled == false else { return }

        emitObservationEvent(
            conversationID: conversationID,
            event: .willHydrate
        )

        let stream = await coordinator.start(
            loadSnapshot: { [weak self] in
                guard let self else { return [] }
                return try await self.loadHydrationEvents(conversationID: conversationID)
            },
            subscribe: {
                // Phase 3: realtime bridging arrives once handleRealtimeEvent is wired (Phase 4).
                eventStream
            }
        )

        let barrierTask = Task { [weak self] in
            await coordinator.waitForBarrierRelease()
            guard Task.isCancelled == false else { return }
            await self?.emitObservationEvent(
                conversationID: conversationID,
                event: .didHydrate
            )
        }

        updateObservation(conversationID: conversationID) { $0.barrierTask = barrierTask }

        var iterator = stream.makeAsyncIterator()

        while Task.isCancelled == false, let event = await iterator.next() {
            emitObservationEvent(
                conversationID: conversationID,
                event: .event(event)
            )
        }

        if Task.isCancelled {
            barrierTask.cancel()
            await stopObservation(
                conversationID: conversationID,
                cancelTask: false,
                cancelBarrierTask: false,
                emitCompletion: false
            )
            return
        }

        _ = await barrierTask.value

        emitObservationEvent(
            conversationID: conversationID,
            event: .completed
        )

        await stopObservation(
            conversationID: conversationID,
            cancelTask: false,
            cancelBarrierTask: false,
            emitCompletion: false
        )
    }

    func loadHydrationEvents(conversationID: UUID) async throws -> [HistorySyncEvent] {
        var events: [HistorySyncEvent] = []

        do {
            if let snapshot = try await conversations.snapshot(conversationID) {
                events.append(.mutation(.upsertConversation(snapshot)))
            }
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_observe_conversation_snapshot_failed", metadata: metadata)
            throw error
        }

        do {
            let ordered = try await messages.orderedMessages(conversationID)
            events.append(contentsOf: ordered.map { HistorySyncEvent.mutation(.upsertMessage($0)) })
        } catch {
            var metadata = baseMetadata(conversationID: conversationID)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_observe_message_snapshot_failed", metadata: metadata)
            throw error
        }

        let cursor = await historyState.loadCursor(for: conversationID)
        events.append(.cursorAdvanced(cursor))

        return events
    }

    func applyResponse(
        response: HistorySyncResponseEvent,
        conversationID: UUID,
        provider: ProviderSnapshot?,
        eventContinuation: AsyncStream<HistorySyncEvent>.Continuation?
    ) async {
        guard Task.isCancelled == false else { return }

        var latestActivity: Date?
        var emittedEvents: [HistorySyncEvent] = []

        for message in response.messages {
            guard Task.isCancelled == false else { return }
            do {
                try await messages.upsert(message)
                emittedEvents.append(.mutation(.upsertMessage(message)))
                if let current = latestActivity {
                    if message.updatedAt > current {
                        latestActivity = message.updatedAt
                    }
                } else {
                    latestActivity = message.updatedAt
                }
            } catch {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["message_id"] = .string(message.id.uuidString.lowercased())
                metadata["error"] = .string(String(describing: error))
                logger.error("history_sync_message_upsert_failed", metadata: metadata)
            }
        }

        if let latestActivity {
            do {
                try await conversations.markActivity(conversationID, latestActivity)
            } catch {
                var metadata = providerMetadata(conversationID: conversationID, provider: provider)
                metadata["error"] = .string(String(describing: error))
                logger.error("history_sync_mark_activity_failed", metadata: metadata)
            }
        }

        do {
            try await historyState.saveCursor(response.cursor, for: conversationID)
            emittedEvents.append(.cursorAdvanced(response.cursor))
        } catch {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_save_cursor_failed", metadata: metadata)
            return
        }

        for event in emittedEvents {
            eventContinuation?.yield(event)
        }

        do {
            let pending = try await tempHistory.pendingMessages(conversationID)
            let pendingIDs = Set(pending.map(\.id))
            let acknowledgedIDs = response.messages.compactMap { message -> UUID? in
                pendingIDs.contains(message.id) ? message.id : nil
            }
            if acknowledgedIDs.isEmpty == false {
                try await tempHistory.markMessagesAcknowledged(acknowledgedIDs)
            }
        } catch {
            var metadata = providerMetadata(conversationID: conversationID, provider: provider)
            metadata["error"] = .string(String(describing: error))
            logger.error("history_sync_ack_mark_failed", metadata: metadata)
        }

        var completionMetadata = providerMetadata(conversationID: conversationID, provider: provider)
        completionMetadata["messages"] = .stringConvertible(response.messages.count)
        logger.info("history_sync_completed", metadata: completionMetadata)
    }

    private func updateObservation(
        conversationID: UUID,
        mutate: (inout Observation) -> Void
    ) {
        guard var observation = observations[conversationID] else { return }
        mutate(&observation)
        observations[conversationID] = observation
    }

    private func emitObservationEvent(
        conversationID: UUID,
        event: HistoryObservationEvent
    ) {
        guard let observation = observations[conversationID] else { return }
        observation.continuation.yield(event)
    }

    func logDispatchError(
        _ error: SyncError,
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) {
        var metadata = providerMetadata(conversationID: conversationID, provider: provider)
        switch error {
        case .connectionUnavailable:
            metadata["reason"] = .string("connection_unavailable")
            logger.warning("history_sync_skipped_connection_unavailable", metadata: metadata)
        case let .requestFailed(message, details):
            metadata["reason"] = .string("request_failed")
            metadata["message"] = .string(message)
            if details.isEmpty == false {
                metadata["details"] = .string(details.description)
            }
            logger.error("history_sync_request_failed", metadata: metadata)
        case .unexpectedAcknowledgement:
            metadata["reason"] = .string("unexpected_ack")
            logger.error("history_sync_unexpected_ack", metadata: metadata)
        }
    }

    nonisolated func baseMetadata(conversationID: UUID) -> Logger.Metadata {
        [
            "conversation_id": .string(conversationID.uuidString.lowercased())
        ]
    }

    nonisolated func providerMetadata(
        conversationID: UUID,
        provider: ProviderSnapshot?
    ) -> Logger.Metadata {
        var metadata = baseMetadata(conversationID: conversationID)
        if let provider {
            metadata["provider_id"] = .string(provider.id.uuidString.lowercased())
            metadata["base_url"] = .string(provider.baseURL)
        }
        return metadata
    }
}

private extension HistoryClientActor {
    func requestSyncResponse(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        if let existing = inflightSyncTasks[conversationID] {
            return try await existing.value
        }

        let realtime = realtime
        let conversations = conversations
        let tempHistory = tempHistory
        let sessionPolicy = sessionPolicy
        let uuid = uuid

        let task = Task<HistorySyncResponseEvent, Swift.Error> {
            try await HistoryClientActor.executeSync(
                conversationID: conversationID,
                cursor: cursor,
                realtime: realtime,
                conversations: conversations,
                tempHistory: tempHistory,
                messages: messages,
                sessionPolicy: sessionPolicy,
                uuid: uuid
            )
        }
        inflightSyncTasks[conversationID] = task

        do {
            let result = try await task.value
            inflightSyncTasks.removeValue(forKey: conversationID)
            return result
        } catch {
            inflightSyncTasks.removeValue(forKey: conversationID)
            throw error
        }
    }

    static func executeSync(
        conversationID: UUID,
        cursor: HistorySyncCursor,
        realtime: ChatRealtimeClient,
        conversations: StorageConversationsClient,
        tempHistory: StorageTempHistoryClient,
        messages: MessagesClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) async throws -> HistorySyncResponseEvent {
        let isConnected = await MainActor.run {
            realtime.connectionState() == .connected
        }

        if isConnected == false {
            let connected = await realtime.waitUntilConnected(sessionPolicy.requestTimeout.timeInterval)
            guard connected else {
                throw SyncError.connectionUnavailable
            }
        }

        let requestID = uuid.next()
        let conversationSnapshot: ConversationSnapshot?
        do {
            conversationSnapshot = try await conversations.snapshot(conversationID)
        } catch {
            conversationSnapshot = nil
        }

        let durableMessages = try await messages.orderedMessages(conversationID)
        let filteredMessages = durableMessages.filter { message in
            let messageCursor = HistorySyncCursor(
                lastUpdatedAt: message.updatedAt,
                lastMessageID: message.id
            )
            return messageCursor.isLexicographicallyAfter(cursor)
        }

        let request = HistorySyncRequestEvent(
            request_id: requestID,
            conversation_id: conversationID,
            cursor: cursor,
            messages: filteredMessages,
            conversation: conversationSnapshot
        )

        let responseEvent = try await realtime.emitWithAck(
            request,
            sessionPolicy.requestTimeout.timeInterval,
            { event in
                if let response = event as? HistorySyncResponseEvent {
                    return response.request_id == requestID
                }
                if let error = event as? ErrorEvent {
                    return error.error.details["request_id"]?.caseInsensitiveCompare(requestID.uuidString) == .orderedSame
                }
                return false
            },
            { event in
                guard let error = event as? ErrorEvent else { return nil }
                return SyncError.requestFailed(message: error.error.message, details: error.error.details)
            }
        )

        guard let response = responseEvent as? HistorySyncResponseEvent else {
            throw SyncError.unexpectedAcknowledgement
        }

        return response
    }

    func finishSync(for conversationID: UUID) {
        guard inflightSyncTasks[conversationID] == nil,
              inflightConversations.contains(conversationID) == false else { return }

        inflightSyncTasks.removeValue(forKey: conversationID)
        guard let continuations = syncWaiters.removeValue(forKey: conversationID) else { return }
        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait(for conversationID: UUID) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if syncWaiters[conversationID] != nil {
                    syncWaiters[conversationID]?.append(continuation)
                } else {
                    syncWaiters[conversationID] = [continuation]
                }

                if inflightSyncTasks[conversationID] == nil && inflightConversations.contains(conversationID) == false {
                    finishSync(for: conversationID)
                }
            }
        } onCancel: {
            Task { await self.cancelWait(conversationID: conversationID) }
        }
    }

    func cancelWait(conversationID: UUID) async {
        guard var waiters = syncWaiters[conversationID], waiters.isEmpty == false else { return }
        let continuation = waiters.removeLast()
        continuation.resume()
        if waiters.isEmpty {
            syncWaiters.removeValue(forKey: conversationID)
        } else {
            syncWaiters[conversationID] = waiters
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = components
        let seconds = Double(components.seconds)
        let attoseconds = Double(components.attoseconds)
        return seconds + attoseconds / 1_000_000_000_000_000_000
    }
}
