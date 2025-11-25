import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct ChatClient: Sendable {
    var setConversationContext: @Sendable (
        _ conversationID: UUID,
        _ provider: ProviderSnapshot,
        _ session: SessionState?
    ) async -> Void

    var submit: @Sendable (
        _ itemsEvent: ConversationItemsCreateEvent
    ) async throws -> Task<LlmResponseResult, Error>

    var resume: @Sendable (
        _ responseEvent: ConversationResponseCreateEvent
    ) async throws -> Task<LlmResponseResult, Error>

    var cancelActive: @Sendable (
        _ conversationID: UUID?
    ) async -> Void

    var requiresConnection: @Sendable (_ conversationID: UUID) async -> Bool

    var reset: @Sendable () async -> Void
}

enum ChatClientError: Error, Equatable {
    case sessionUnavailable(conversationID: UUID)
    case missingContext(conversationID: UUID)
    case missingResponseEnvelope(conversationID: UUID)
    case missingCorrelation(messageID: UUID)
    case providerMismatch(conversationID: UUID, expectedProvider: UUID, actualProvider: UUID)
    case sessionNotConnected(conversationID: UUID)
}

private enum ChatClientKey: DependencyKey {
    static let liveValue = ChatClient.unimplemented
    static let testValue = ChatClient.testValue
    static let previewValue = ChatClient.testValue
}

extension DependencyValues {
    var chat: ChatClient {
        get { self[ChatClientKey.self] }
        set { self[ChatClientKey.self] = newValue }
    }
}
