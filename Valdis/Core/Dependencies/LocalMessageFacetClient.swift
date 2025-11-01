import Dependencies
import Foundation
import XCTestDynamicOverlay

struct LocalMessageRequest: Sendable, Equatable {
    var descriptor: ProviderDescriptor
    var conversationID: UUID
    var items: [ConversationItemsCreateEvent.Item]
    var model: String
    var params: LLMParams?
    var source: LocalMessageSource

    init(
        descriptor: ProviderDescriptor,
        conversationID: UUID,
        items: [ConversationItemsCreateEvent.Item],
        model: String,
        params: LLMParams?,
        source: LocalMessageSource
    ) {
        self.descriptor = descriptor
        self.conversationID = conversationID
        self.items = items
        self.model = model
        self.params = params
        self.source = source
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
    var submit: @Sendable (_ request: LocalMessageRequest) async throws -> Void
}

extension LocalMessageFacetClient {
    static let unimplemented = Self(
        submit: { _ in
            XCTFail("LocalMessageFacetClient.submit is unimplemented")
        }
    )

    static let testValue = Self(submit: { _ in })

    static func live(facet: LocalMessageFacet) -> Self {
        Self(
            submit: { request in
                try await facet.submit(request)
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
