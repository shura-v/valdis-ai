import Foundation

actor ServerBackedHistoryProvider: HistoryProvider {
    private struct Subscriber {
        var continuation: AsyncStream<HistorySyncEvent>.Continuation
    }

    enum TerminationOutcome {
        case completed
        case failed(HistorySyncError)
    }

    private let storageClient: StorageClient
    private let loadHydrateEvents: @Sendable (HistorySyncCursor) async throws -> [RealtimeEventEnvelope]
    private let makeSessionEvents: @Sendable () -> AsyncStream<RealtimeSessionEvent>

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?
    private var currentCursor = HistorySyncCursor()
    fileprivate nonisolated let terminationBag = TerminationBag()

    init(
        storageClient: StorageClient,
        hydrate: @escaping @Sendable (HistorySyncCursor) async throws -> [RealtimeEventEnvelope] = { _ in [] },
        sessionEvents: @escaping @Sendable () -> AsyncStream<RealtimeSessionEvent>
    ) {
        self.storageClient = storageClient
        loadHydrateEvents = hydrate
        makeSessionEvents = sessionEvents
    }

    deinit {
        terminationBag.finishAllCompleted()
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        try Task.checkCancellation()
        currentCursor = cursor

        let envelopes = try await loadHydrateEvents(cursor)
        try Task.checkCancellation()

        guard envelopes.isEmpty == false else { return [] }

        var historyEvents: [HistorySyncEvent] = []

        var messageEvents: [ConversationItemAddedEvent] = []
        var remainingEnvelopes: [RealtimeEventEnvelope] = []

        for envelope in envelopes {
            if envelope.type == .conversationItemAdded,
               let message = envelope.decode(ConversationItemAddedEvent.self) {
                messageEvents.append(message)
            } else {
                remainingEnvelopes.append(envelope)
            }
        }

        if messageEvents.isEmpty == false {
            let sorted = messageEvents.sorted(by: Self.compareMessages)
            for message in sorted {
                let mapped = await handleMessageCreated(message)
                historyEvents.append(contentsOf: mapped)
            }
        }

        for envelope in remainingEnvelopes {
            let mapped = await map(envelope: envelope)
            historyEvents.append(contentsOf: mapped)
        }

        return historyEvents
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: HistorySyncEvent.self,
            bufferingPolicy: .bufferingOldest(HistoryProviderConfiguration.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            _ = Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.removeSubscriber(id: identifier)
            }
        }

        addSubscriber(id: identifier, continuation: continuation)
        startEventsIfNeeded()
        return stream
    }
}

extension ServerBackedHistoryProvider {
    private static func compareMessages(
        _ lhs: ConversationItemAddedEvent,
        _ rhs: ConversationItemAddedEvent
    ) -> Bool {
        if lhs.updatedAt == rhs.updatedAt {
            return lhs.messageID.uuidString.lowercased() < rhs.messageID.uuidString.lowercased()
        }
        return lhs.updatedAt < rhs.updatedAt
    }

    fileprivate func startEventsIfNeeded() {
        guard outcome == nil, eventTask == nil else { return }
        eventTask = Task<Void, Never> { [weak self, makeSessionEvents] in
            let stream = makeSessionEvents()
            for await sessionEvent in stream {
                await self?.handle(sessionEvent)
            }
            await self?.finish(with: .completed)
        }
    }

    fileprivate func handle(_ sessionEvent: RealtimeSessionEvent) async {
        let mapped = await map(sessionEvent: sessionEvent)
        await broadcast(mapped)
    }

    fileprivate func broadcast(_ events: [HistorySyncEvent]) async {
        guard outcome == nil else { return }
        guard events.isEmpty == false else { return }

        for event in events {
            if case .failure(let error) = event {
                finish(with: .failed(error))
                return
            }

            for subscriber in subscribers.values {
                subscriber.continuation.yield(event)
            }
        }
    }

    fileprivate func addSubscriber(id: UUID, continuation: AsyncStream<HistorySyncEvent>.Continuation) {
        if let outcome {
            replayTermination(outcome, to: continuation)
            return
        }

        subscribers[id] = Subscriber(continuation: continuation)
        terminationBag.insert(id: id, continuation: continuation)
    }

    fileprivate func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
        terminationBag.remove(id: id)
        if subscribers.isEmpty {
            eventTask?.cancel()
            eventTask = nil
        }
    }

    fileprivate func finish(with outcome: TerminationOutcome, alreadyDeliveredError: Bool = false) {
        guard self.outcome == nil else { return }
        self.outcome = outcome

        let localSubscribers = subscribers
        subscribers.removeAll()

        for subscriber in localSubscribers.values {
            switch outcome {
            case .completed:
                subscriber.continuation.finish()
            case .failed(let error):
                if alreadyDeliveredError == false {
                    subscriber.continuation.yield(.failure(error))
                }
                subscriber.continuation.finish()
            }
        }

        eventTask?.cancel()
        eventTask = nil

        switch outcome {
        case .completed:
            terminationBag.finishAllCompleted()
        case .failed(let error):
            terminationBag.finishAllFailed(error, alreadyDeliveredError: alreadyDeliveredError)
        }
    }

    fileprivate func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<HistorySyncEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()
        case .failed(let error):
            continuation.yield(.failure(error))
            continuation.finish()
        }
    }

    fileprivate func map(sessionEvent: RealtimeSessionEvent) async -> [HistorySyncEvent] {
        switch sessionEvent {
        case .connected:
            return []

        case .disconnected(let disconnection):
            let message = disconnection.reason ?? "Session disconnected"
            let error = HistorySyncError(
                message: message,
                details: ["willRetry": String(disconnection.willRetry)]
            )
            return disconnection.willRetry ? [] : [.failure(error)]

        case .failure(let failure):
            let error = HistorySyncError(
                message: failure.error.message,
                details: failure.error.details
            )
            return [.failure(error)]

        case .message(let envelope):
            return await map(envelope: envelope)
        }
    }

    fileprivate func map(envelope: RealtimeEventEnvelope) async -> [HistorySyncEvent] {
        switch envelope.type {
        case .error:
            guard let event = envelope.decode(ErrorEvent.self) else { return [] }
            let error = HistorySyncError(
                message: event.error.message,
                details: event.error.details
            )
            return [.failure(error)]

        case .conversationCreated:
            guard let event = envelope.decode(ConversationCreatedEvent.self) else { return [] }
            return await handleConversationCreated(event)

        case .conversationUpdated:
            guard let event = envelope.decode(ConversationUpdatedEvent.self) else { return [] }
            return await handleConversationUpdated(event)

        case .conversationDeleted:
            guard let event = envelope.decode(ConversationDeletedEvent.self) else { return [] }
            return await handleConversationDeleted(event)

        case .conversationItemAdded:
            guard let event = envelope.decode(ConversationItemAddedEvent.self) else { return [] }
            return await handleMessageCreated(event)

        case .historySyncResponse:
            guard let response = envelope.decode(HistorySyncResponseEvent.self) else { return [] }
            return await handleHistorySyncResponse(response)

        case .providerTagsResponse,
             .conversationItemsCreate,
             .conversationItemIgnored,
             .conversationItemUpdated,
             .conversationResponseCreated,
             .conversationResponseCompleted,
             .conversationResponseFailed,
             .conversationResponseCancelled,
             .historySyncRequest,
             .conversationHistoryRequest,
             .conversationSubscribe,
             .conversationListRequest,
             .conversationRenameRequest,
             .conversationDeleteRequest,
             .providerProbeRequest,
             .providerTagsRequest,
             .conversationListResponse,
             .conversationHistoryResponse,
             .providerProbeResponse:
            return []
        }
    }

    fileprivate func handleConversationCreated(
        _ event: ConversationCreatedEvent
    ) async -> [HistorySyncEvent] {
        guard let dto = event.conversation else { return [] }
        let snapshots = snapshots(from: dto)

        do {
            try await storageClient.tempHistory.promoteConversation(snapshots.temp, snapshots.durable)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to promote conversation",
                details: [
                    "conversation_id": event.conversationID.uuidString,
                    "error": String(describing: error)
                ]
            )
            return [.failure(failure)]
        }

        return [
            .mutation(
                .promoteConversation(temp: snapshots.temp, durable: snapshots.durable)
            )
        ]
    }

    fileprivate func handleConversationUpdated(
        _ event: ConversationUpdatedEvent
    ) async -> [HistorySyncEvent] {
        let snapshots = snapshots(from: event.conversation)

        do {
            try await storageClient.tempHistory.promoteConversation(snapshots.temp, snapshots.durable)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to promote conversation",
                details: [
                    "conversation_id": event.conversationID.uuidString,
                    "error": String(describing: error)
                ]
            )
            return [.failure(failure)]
        }

        do {
            try await storageClient.conversations.importConversation(event.conversation)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to import conversation",
                details: [
                    "conversation_id": event.conversationID.uuidString,
                    "error": String(describing: error)
                ]
            )
            return [.failure(failure)]
        }

        return [.mutation(.upsertConversation(snapshots.durable))]
    }

    fileprivate func handleConversationDeleted(
        _ event: ConversationDeletedEvent
    ) async -> [HistorySyncEvent] {
        do {
            try await storageClient.tempHistory.deleteConversation(event.conversationID)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to delete temp conversation",
                details: [
                    "conversation_id": event.conversationID.uuidString,
                    "error": String(describing: error)
                ]
            )
            return [.failure(failure)]
        }

        do {
            _ = try await storageClient.conversations.delete(event.conversationID)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to delete conversation",
                details: [
                    "conversation_id": event.conversationID.uuidString,
                    "error": String(describing: error)
                ]
            )
            return [.failure(failure)]
        }

        return [.mutation(.deleteConversation(event.conversationID))]
    }

    fileprivate func handleMessageCreated(
        _ message: ConversationItemAddedEvent
    ) async -> [HistorySyncEvent] {
        let eventCursor = HistorySyncCursor(
            lastUpdatedAt: message.updatedAt,
            lastMessageID: message.messageID
        )

        guard eventCursor.isLexicographicallyAfter(currentCursor) else {
            return []
        }

        let tempSnapshot = TempMessageSnapshot(
            id: message.messageID,
            conversationId: message.conversationID,
            role: message.role,
            text: message.text,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt,
            isAcknowledged: true
        )

        let durableSnapshot = MessageSnapshot(
            id: message.messageID,
            conversationId: message.conversationID,
            seq: message.seq,
            isDeleted: message.isDeleted,
            role: message.role,
            text: message.text,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt
        )

        let promotionResult: MessagePromotionResult
        do {
            promotionResult = try await storageClient.tempHistory.promoteMessage(tempSnapshot, durableSnapshot)
        } catch {
            let failure = HistorySyncError(
                message: "Failed to promote message",
                details: ["id": message.messageID.uuidString, "error": String(describing: error)]
            )
            return [.failure(failure)]
        }

        let previousCursor = currentCursor
        let candidateCursor = HistorySyncCursor(
            lastUpdatedAt: promotionResult.cursor.lastSyncTimestamp,
            lastMessageID: promotionResult.cursor.lastMessageID
        )

        let didAdvanceCursor = candidateCursor.isLexicographicallyAfter(previousCursor)
        if didAdvanceCursor {
            currentCursor = candidateCursor
        }

        var events: [HistorySyncEvent] = []
        if promotionResult.promotedMessageIDs.contains(durableSnapshot.id) {
            if message.isDeleted {
                events.append(.mutation(.deleteMessage(message.messageID)))
            } else {
                events.append(.mutation(.promoteMessage(temp: tempSnapshot, durable: durableSnapshot)))
            }
        }
        if didAdvanceCursor {
            events.append(.cursorAdvanced(candidateCursor))
        }
        return events
    }

    fileprivate func handleHistorySyncResponse(
        _ response: HistorySyncResponseEvent
    ) async -> [HistorySyncEvent] {
        guard response.messages.isEmpty == false else {
            if response.cursor.isLexicographicallyAfter(currentCursor) {
                currentCursor = response.cursor
                return [.cursorAdvanced(response.cursor)]
            }
            return []
        }

        let sortedMessages = response.messages.sorted(by: Self.compareSnapshots)
        var aggregated: [HistorySyncEvent] = []

        for snapshot in sortedMessages {
            let event = ConversationItemAddedEvent(
                conversationID: snapshot.conversationId,
                messageID: snapshot.id,
                seq: snapshot.seq,
                role: snapshot.role,
                text: snapshot.text,
                createdAt: snapshot.createdAt,
                updatedAt: snapshot.updatedAt,
                isDeleted: snapshot.isDeleted
            )
            let mapped = await handleMessageCreated(event)
            aggregated.append(contentsOf: mapped)
        }

        if response.cursor.isLexicographicallyAfter(currentCursor) {
            currentCursor = response.cursor
            aggregated.append(.cursorAdvanced(response.cursor))
        }

        return aggregated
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
}

private extension ServerBackedHistoryProvider {
    static func compareSnapshots(
        _ lhs: MessageSnapshot,
        _ rhs: MessageSnapshot
    ) -> Bool {
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt < rhs.updatedAt
        }

        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }
}

private final class TerminationBag {
    private let lock = NSLock()
    private var subs: [UUID: AsyncStream<HistorySyncEvent>.Continuation] = [:]

    func insert(id: UUID, continuation: AsyncStream<HistorySyncEvent>.Continuation) {
        lock.lock()
        subs[id] = continuation
        lock.unlock()
    }

    func remove(id: UUID) {
        lock.lock()
        subs.removeValue(forKey: id)
        lock.unlock()
    }

    func finishAllCompleted() {
        lock.lock()
        let values = Array(subs.values)
        subs.removeAll()
        lock.unlock()
        for c in values { c.finish() }
    }

    func finishAllFailed(_ error: HistorySyncError, alreadyDeliveredError: Bool) {
        lock.lock()
        let values = Array(subs.values)
        subs.removeAll()
        lock.unlock()
        for c in values {
            if !alreadyDeliveredError { c.yield(.failure(error)) }
            c.finish()
        }
    }
}

extension TerminationBag: @unchecked Sendable {}
