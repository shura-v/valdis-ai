import Foundation

extension ChatClientError {
    init(_ error: ChatCoordinator.ChatCoordinatorError) {
        switch error {
        case let .missingDescriptor(conversationID):
            self = .missingContext(conversationID: conversationID)
        case let .missingResponseEnvelope(conversationID):
            self = .missingResponseEnvelope(conversationID: conversationID)
        case let .missingCorrelation(messageID):
            self = .missingCorrelation(messageID: messageID)
        case let .sessionUnavailable(conversationID):
            self = .sessionUnavailable(conversationID: conversationID)
        case let .providerMismatch(conversationID, expected, actual):
            self = .providerMismatch(
                conversationID: conversationID,
                expectedProvider: expected,
                actualProvider: actual
            )
        case let .sessionNotConnected(conversationID):
            self = .sessionNotConnected(conversationID: conversationID)
        }
    }

    init(_ error: InferenceSessionsError, conversationID: UUID) {
        switch error {
        case .sessionUnavailable:
            self = .sessionUnavailable(conversationID: conversationID)
        case .sessionNotConnected:
            self = .sessionNotConnected(conversationID: conversationID)
        case .providerUnavailable, .unsupportedCapability:
            self = .sessionUnavailable(conversationID: conversationID)
        }
    }
}
