import Foundation
import Logging

actor ServerBackedMessageFacet {
    internal let conversations: ConversationsClient
    internal let messages: MessagesClient
    internal let conversationDeletion: ConversationDeletionClient
    internal let attachmentBinaryResolver: AttachmentBinaryResolver
    internal let attachmentDownloadClient: AttachmentDownloadClient
    internal let dateProvider: DateProvider
    internal let eventEmitter: any RealtimeEventEmitting
    internal let logger: Logger
    internal let capabilitySessions: CapabilitySessionsClient
    internal let inferenceSessions: InferenceSessionsClient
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
        messages: MessagesClient = .unimplemented,
        conversationDeletion: ConversationDeletionClient = .unimplemented,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentDownloadClient: AttachmentDownloadClient = .noop,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider = .live,
        logger: Logger = Logger(label: "Conversations.ServerBackedMessageFacet"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) {
        self.conversations = conversations
        self.messages = messages
        self.conversationDeletion = conversationDeletion
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentDownloadClient = attachmentDownloadClient
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        Task { [weak self] in
            await self?.startSessionObservation()
        }
    }

    deinit {
        sessionObservationTask?.cancel()
    }
}
