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
                importConversation: { _, _ in },
                importConversations: { _ in },
                create: { _, _, _ in UUID() },
                createWithId: { _, _, _, _ in },
                upsert: { _ in },
                rename: { _, _ in nil },
                delete: { _ in nil },
                markActivity: { _, _ in },
                updateState: { _, _, _, _ in },
                setDeletionState: { _, _ in },
                deletionState: { _ in nil },
                snapshot: { _ in nil },
                listOrderedByActivity: { [] }
            ),
            lastResource: .init(snapshot: { _ in nil }),
            attachments: .init(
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
        let schema = Schema(versionedSchema: AppSchemaV6.self)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(
            for: schema,
            configurations: [configuration]
        )
        let secrets = LockedValue<[String: HttpConnectionRepo.SecretClient.Item]>([:])
        return Storage(container: container, httpSecrets: .init(
            read: { key in secrets.withValue { $0[key] } },
            write: { edit in
                let result: Result<Void, any Error> = secrets.withValue { store in
                    switch edit {
                    case let .add(key, item):
                        guard store[key] == nil else {
                            return .failure(AppError(code: .provider(.credentialUnavailable)))
                        }
                        store[key] = item
                        return .success(())
                    case let .remove(key, item):
                        guard store[key] == item else {
                            return .failure(AppError(code: .provider(.credentialUnavailable)))
                        }
                        store.removeValue(forKey: key)
                        return .success(())
                    }
                }
                try result.get()
            }
        ))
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
    capability override: Capability? = nil,
    resourceID: String = ""
) -> RoleSelectionRecord {
    RoleSelectionRecord(
        capability: override ?? snapshot.capability,
        instanceId: snapshot.id,
        resourceID: resourceID,
        paramsJSON: Data(),
        updatedAt: Date()
    )
}

func applySelection(
    _ snapshot: ProviderSnapshot?,
    capability: Capability,
    registry: CapabilitySessionRegistry,
    store: ProviderSnapshotStore,
    resourceID: String = ""
) async throws {
    let existing = await store.list(capability: capability)
    for provider in existing {
        await store.remove(provider.id)
    }
    if let snapshot {
        await store.upsert(snapshot)
    }
    let record = snapshot.map {
        makeSelectionRecord(
            for: $0,
            capability: capability,
            resourceID: resourceID
        )
    }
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
