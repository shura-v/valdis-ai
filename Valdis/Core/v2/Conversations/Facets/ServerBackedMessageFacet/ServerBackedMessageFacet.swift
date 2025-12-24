import Foundation
import Logging

actor ServerBackedMessageFacet {
    internal let conversations: ConversationsClient
    internal let tempHistory: StorageTempHistoryClient
    internal let dateProvider: DateProvider
    internal let eventEmitter: any RealtimeEventEmitting
    internal let logger: Logger
    internal let capabilitySessions: CapabilitySessionsClient
    internal let inferenceSessions: InferenceSessionsClient
    internal let realtimeBlocks: RealtimeBlocksClient
    internal var activeInferencesByConversation: [UUID: ActiveInference] = [:]
    internal var observersByResponse: [UUID: Task<Void, Never>] = [:]
    internal var latestSessionState: SessionState?
    internal var sessionObservationTask: Task<Void, Never>?

    internal struct ActiveInference: Sendable {
        var responseID: UUID
        var sessionState: SessionState
    }

    init(
        conversations: ConversationsClient,
        tempHistory: StorageTempHistoryClient,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider = .live,
        logger: Logger = Logger(label: "Conversations.ServerBackedMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        realtimeBlocks: RealtimeBlocksClient = .noop
    ) {
        self.conversations = conversations
        self.tempHistory = tempHistory
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        self.realtimeBlocks = realtimeBlocks
        Task { [weak self] in
            await self?.startSessionObservation()
        }
    }

    deinit {
        sessionObservationTask?.cancel()
    }

    internal func snapshots(from dto: ConversationDTO) -> (temp: TempConversationSnapshot, durable: ConversationSnapshot) {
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
