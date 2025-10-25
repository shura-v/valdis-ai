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
            conversations: .init(
                importConversation: { _ in },
                importConversations: { _ in },
                create: { _, _, _ in UUID() },
                createWithId: { _, _, _, _ in },
                upsert: { _ in },
                rename: { _, _ in nil },
                delete: { _ in nil },
                markActivity: { _, _ in },
                updateState: { _, _ in },
                setDeletionState: { _, _ in },
                deletionState: { _ in nil },
                snapshot: { _ in nil },
                listOrderedByActivity: { [] }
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
