import Dependencies
import Foundation
import XCTestDynamicOverlay

struct ConversationTitleGeneratorClient: Sendable {
    var generate: @Sendable (_ id: UUID, _ force: Bool) async -> Void
}

extension ConversationTitleGeneratorClient {
    static let unimplemented = Self(
        generate: { _, _ in
#if DEBUG
            XCTFail("ConversationTitleGeneratorClient.generate is unimplemented")
#endif
        }
    )

    static let testValue = Self(generate: { _, _ in })

    static func live(generator: ConversationTitleGenerator) -> Self {
        Self(
            generate: { id, force in
                await generator.requestGeneration(
                    conversationId: id,
                    request: nil,
                    force: force,
                    waitForCompletion: true
                )
            }
        )
    }
}

private enum ConversationTitleGeneratorClientKey: DependencyKey {
    static let liveValue = ConversationTitleGeneratorClient.unimplemented
    static let testValue = ConversationTitleGeneratorClient.testValue
}

extension DependencyValues {
    var conversationTitleGenerator: ConversationTitleGeneratorClient {
        get { self[ConversationTitleGeneratorClientKey.self] }
        set { self[ConversationTitleGeneratorClientKey.self] = newValue }
    }
}
