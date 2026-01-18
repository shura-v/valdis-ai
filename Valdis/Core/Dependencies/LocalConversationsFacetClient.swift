import Foundation
import XCTestDynamicOverlay

struct LocalConversationsFacetClient: Sendable {
    var create: @Sendable (_ id: UUID, _ title: String?) async throws -> Void
    var edit: @Sendable (_ id: UUID, _ title: String?) async throws -> Void
    var delete: @Sendable (_ id: UUID) async throws -> Void
}

extension LocalConversationsFacetClient {
    static let unimplemented = Self(
        create: { _, _ in
            XCTFail("LocalConversationsFacetClient.create is unimplemented")
        },
        edit: { _, _ in
            XCTFail("LocalConversationsFacetClient.edit is unimplemented")
        },
        delete: { _ in
            XCTFail("LocalConversationsFacetClient.delete is unimplemented")
        }
    )

    static let testValue = Self(
        create: { _, _ in },
        edit: { _, _ in },
        delete: { _ in }
    )

    static func live(facet: LocalConversationsFacet) -> Self {
        Self(
            create: { id, title in
                try await facet.createConversation(id: id, title: title)
            },
            edit: { id, title in
                try await facet.editConversation(id: id, title: title)
            },
            delete: { id in
                try await facet.deleteConversation(id: id)
            }
        )
    }
}
