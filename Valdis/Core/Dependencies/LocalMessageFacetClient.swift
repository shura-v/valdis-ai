import Dependencies
import Foundation
import XCTestDynamicOverlay

struct LocalMessageRequest: Sendable, Equatable {
    var provider: ProviderSnapshot
    var session: SessionState?
    var conversationID: UUID
    var items: [ConversationItemsCreateEvent.Item]
    var model: String?
    var params: LLMParams?
    var source: LocalMessageSource
    var replyTo: UUID?
    var requestID: UUID?
    var responseID: UUID?

    init(
        provider: ProviderSnapshot,
        session: SessionState? = nil,
        conversationID: UUID,
        items: [ConversationItemsCreateEvent.Item],
        model: String? = nil,
        params: LLMParams?,
        source: LocalMessageSource,
        replyTo: UUID? = nil,
        requestID: UUID? = nil,
        responseID: UUID? = nil
    ) {
        self.provider = provider
        self.session = session
        self.conversationID = conversationID
        self.items = items
        self.model = model
        self.params = params
        self.source = source
        self.replyTo = replyTo
        self.requestID = requestID
        self.responseID = responseID
    }
}

enum LocalMessageSource: Equatable, Sendable {
    case ui
    case realtime(connectionId: UUID)

    var connectionId: UUID? {
        switch self {
        case .ui:
            return nil
        case let .realtime(connectionId):
            return connectionId
        }
    }
}

struct LocalMessageFacetClient: Sendable {
    var ingest: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var startResponse: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var submit: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var cancelActiveForConnection: @Sendable (_ connectionId: UUID) async -> Void
}

extension LocalMessageFacetClient {
    static let unimplemented = Self(
        ingest: { _ in
            XCTFail("LocalMessageFacetClient.ingest is unimplemented")
        },
        startResponse: { _ in
            XCTFail("LocalMessageFacetClient.startResponse is unimplemented")
        },
        submit: { _ in
            XCTFail("LocalMessageFacetClient.submit is unimplemented")
        },
        cancelActiveForConnection: { _ in
            XCTFail("LocalMessageFacetClient.cancelActiveForConnection is unimplemented")
        }
    )

    static let testValue = Self(
        ingest: { _ in },
        startResponse: { _ in },
        submit: { _ in },
        cancelActiveForConnection: { _ in }
    )

    static func live(facet: LocalMessageFacet) -> Self {
        Self(
            ingest: { request in
                try await facet.ingest(request)
            },
            startResponse: { request in
                try await facet.startResponse(request)
            },
            submit: { request in
                try await facet.submit(request)
            },
            cancelActiveForConnection: { connectionId in
                await facet.cancelActiveForConnection(connectionId)
            }
        )
    }
}

private enum LocalMessageFacetClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = LocalMessageFacetClient.unimplemented
    static let testValue = LocalMessageFacetClient.testValue
    static let previewValue = LocalMessageFacetClient.testValue
}

extension DependencyValues {
    var localMessageFacet: LocalMessageFacetClient {
        get { self[LocalMessageFacetClientKey.self] }
        set { self[LocalMessageFacetClientKey.self] = newValue }
    }
}
