import Foundation
import SwiftData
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

extension StorageClient {
    static var testNoop: Self {
        Self(
            selections: .init(
                apply: { _ in },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .init(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            installables: .init(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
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
                promoteMessage: { _, _ async throws -> MessagePromotionResult in
                    MessagePromotionResult(
                        promotedMessageIDs: [],
                        cursor: MessagePromotionCursor(),
                        didAdvanceCursor: false
                    )
                },
                hasPendingMessages: { _ async throws in false },
                pendingMessages: { _ async throws in [] },
                markMessagesAcknowledged: { _ async throws in },
                deleteConversation: { _ async throws in },
                deleteMessage: { _ async throws in }
            )
        )
    }
}

extension Storage {
    /// Builds an in-memory SwiftData container configured with every workflow storage model.
    ///
    /// Tests can call this helper to ensure each run starts from a clean persistence layer.
    static func makeInMemoryTestStorage() throws -> Storage {
        let schema: Schema = Schema([
            Conversation.self,
            Message.self,
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
            TempConversation.self,
            TempMessage.self,
            HistoryState.self
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: schema,
            configurations: [configuration]
        )
        return Storage(container: container)
    }
}
