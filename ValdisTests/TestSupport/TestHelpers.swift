import ComposableArchitecture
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
                snapshot: { _, _, _ in nil },
                markIncomplete: { _, _, _, _ in },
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
                updateState: { _, _, _ in },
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
                deleteMessage: { _ async throws in },
                conversationSnapshot: { _ async throws in nil }
            ),
            lastResource: .init(snapshot: { _ in nil }),
            draftAttachments: .init(
                snapshot: { _ in nil },
                snapshots: { _ in [] },
                upsert: { _ in },
                delete: { _ in },
                deleteMany: { _ in }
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
            DraftAttachment.self,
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

actor ProviderSnapshotStore {
    private var snapshots: [UUID: ProviderSnapshot] = [:]

    func upsert(_ snapshot: ProviderSnapshot) {
        snapshots[snapshot.id] = snapshot
    }

    func remove(_ id: UUID) {
        snapshots.removeValue(forKey: id)
    }

    func list(capability: Capability) -> [ProviderSnapshot] {
        snapshots.values.filter { $0.capability == capability }
    }

    func snapshot(for id: UUID) -> ProviderSnapshot? {
        snapshots[id]
    }

    func kind(for id: UUID) -> ProviderKind? {
        snapshots[id]?.kind
    }
}

extension StorageProviderInstancesClient {
    static func test(store: ProviderSnapshotStore) -> Self {
        Self(
            list: { capability in
                await store.list(capability: capability)
            },
            edit: { _ in nil },
            snapshot: { id in
                await store.snapshot(for: id)
            },
            kind: { id in
                await store.kind(for: id)
            },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}

func makeSelectionRecord(
    for snapshot: ProviderSnapshot,
    capability override: Capability? = nil
) -> RoleSelectionRecord {
    RoleSelectionRecord(
        capability: override ?? snapshot.capability,
        instanceId: snapshot.id,
        resourceID: "",
        paramsJSON: Data(),
        updatedAt: Date()
    )
}

func applySelection(
    _ snapshot: ProviderSnapshot?,
    capability: Capability,
    registry: CapabilitySessionRegistry,
    store: ProviderSnapshotStore
) async throws {
    let existing = await store.list(capability: capability)
    for provider in existing {
        await store.remove(provider.id)
    }
    if let snapshot {
        await store.upsert(snapshot)
    }
    let record = snapshot.map { makeSelectionRecord(for: $0, capability: capability) }
    try await registry.applySelectionRecord(record, capability: capability)
}

@MainActor
extension CapabilityStoreDependency {
    static func mock(
        entries: [Capability: CapabilityStore.State.Entry],
        configure: ((StoreOf<CapabilityStore>) -> Void)? = nil
    ) -> Self {
        let store = Store(initialState: CapabilityStore.State(entries: entries)) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { state, action in
                switch action {
                case let ._selectionChanged(capability, record):
                    state.setSelection(record, for: capability)
                case let ._providersChanged(capability, providers):
                    state.setProviders(providers, for: capability)
                case let ._installablesChanged(capability, installables):
                    state.setInstallables(installables, for: capability)
                case .task:
                    return .none
                }
                return .none
            }
        }
        configure?(store)
        return .live(store: store)
    }
}
