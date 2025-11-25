import Foundation
import Logging

actor ChatCoordinator {
    struct ConversationContext: Sendable {
        var provider: ProviderSnapshot
        var session: SessionState?
    }

    struct ActiveResponse: Sendable {
        var responseID: UUID
        var conversationID: UUID
        var provider: ProviderSnapshot
        var session: SessionState?
        var task: Task<LlmResponseResult, Error>?
        var isCancelling: Bool = false
    }

    enum ChatCoordinatorError: Error, Equatable {
        case missingDescriptor(conversationID: UUID)
        case missingResponseEnvelope(conversationID: UUID)
        case missingCorrelation(messageID: UUID)
        case sessionUnavailable(conversationID: UUID)
        case providerMismatch(conversationID: UUID, expected: UUID, actual: UUID)
        case sessionNotConnected(conversationID: UUID)
    }

    internal let logger = Logger(label: "ChatClientCoordinator")
    internal let capabilitySessions: CapabilitySessionsClient
    internal let inferenceSessions: InferenceSessionsClient

    internal var contexts: [UUID: ConversationContext] = [:]
    internal var activeResponses: [UUID: UUID] = [:]
    internal var responses: [UUID: ActiveResponse] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        inferenceSessions: InferenceSessionsClient
    ) {
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
    }
}
