import Foundation
@testable import Valdis

actor CallCounter {
    private var value = 0

    func next() -> Int {
        value &+= 1
        return value
    }
}

actor CancellationRecorder {
    private var count = 0

    func increment() {
        count &+= 1
    }

    func value() -> Int {
        count
    }
}

extension WorkflowStorageClient {
    static var testNoop: Self {
        Self(
            selections: .init(apply: { _ in }),
            providerInstances: .init(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: .init(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil }
            ),
            tempHistory: .init(
                createConversation: { _ async throws in },
                createMessage: { _ async throws in },
                promoteConversation: { _, _ async throws in },
                promoteMessage: { _, _ async throws in },
                deleteConversation: { _ async throws in },
                deleteMessage: { _ async throws in }
            )
        )
    }
}
