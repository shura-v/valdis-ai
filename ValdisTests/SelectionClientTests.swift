import Logging
import XCTest
@testable import Valdis

@MainActor
final class SelectionClientTests: XCTestCase {
    func testInitialSelectionResetsBeforeApply() async throws {
        let harness = SelectionClientTestHarness()
        let stream = await harness.client.stream()
        var iterator: AsyncThrowingStream<SelectionClientEvent, Error>.Iterator? = stream.makeAsyncIterator()

        guard let event = try await iterator?.next() else {
            XCTFail("Expected initial selection event")
            return
        }
        let currentProvider = await harness.currentProvider()
        XCTAssertEqual(event, .selectionApplied(CapabilitySessionSelection(llm: currentProvider)))
        iterator = nil

        let order = await harness.recorder.entries
        let providerId = await harness.currentProvider()?.id.uuidString ?? "nil"
        XCTAssertEqual(
            order,
            [
                "reset:llm",
                "chat.reset",
                "update:provider:\(providerId)"
            ]
        )
    }

    func testSelectionChangeTriggersReapply() async throws {
        let harness = SelectionClientTestHarness()
        let stream = await harness.client.stream()
        var iterator: AsyncThrowingStream<SelectionClientEvent, Error>.Iterator? = stream.makeAsyncIterator()

        _ = try await iterator?.next()

        let nextProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: "https://example.com",
            authKind: .bearer,
            keychainRef: "kc.remote",
            credentials: "token",
            updatedAt: Date(timeIntervalSince1970: 50)
        )
        await harness.updateProvider(nextProvider)

        guard let event = try await iterator?.next() else {
            XCTFail("Expected selection event for change")
            return
        }
        if case let .selectionApplied(selection) = event {
            XCTAssertEqual(selection.llm?.id, nextProvider.id)
        } else {
            XCTFail("Expected selectionApplied event")
        }
        iterator = nil

        let order = await harness.recorder.entries
        let updateCalls = order.filter { $0.hasPrefix("update:provider") }
        XCTAssertEqual(updateCalls.count, 2)
    }

    func testProviderConfigurationChangeWithSameIdTriggersReset() async throws {
        let harness = SelectionClientTestHarness()
        let stream = await harness.client.stream()
        var iterator: AsyncThrowingStream<SelectionClientEvent, Error>.Iterator? = stream.makeAsyncIterator()

        _ = try await iterator?.next()

        guard var currentProvider = await harness.currentProvider() else {
            XCTFail("Missing initial provider")
            return
        }
        currentProvider.baseURL = "https://new-endpoint.example.com"
        currentProvider.updatedAt = Date(timeIntervalSince1970: 999)
        await harness.updateProvider(currentProvider)

        guard let nextEvent = try await iterator?.next() else {
            XCTFail("Expected event after provider update")
            return
        }
        XCTAssertEqual(
            nextEvent,
            SelectionClientEvent.selectionApplied(CapabilitySessionSelection(llm: currentProvider))
        )
        iterator = nil

        let providerId = currentProvider.id.uuidString
        let expectedPattern = [
            "reset:llm",
            "chat.reset",
            "update:provider:\(providerId)"
        ]
        let entries = await harness.recorder.entries
        XCTAssertEqual(entries, expectedPattern + expectedPattern)
    }
}

@MainActor
private final class SelectionClientTestHarness {
    let recorder = CallRecorder()
    let client: SelectionClient

    private let storage: SelectionStorage
    private let providers: ProviderStore

    init() {
        let initialProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost",
            authKind: .bearer,
            keychainRef: "kc.initial",
            credentials: nil,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        let initialRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: initialProvider.id,
            resourceID: "resource",
            paramsJSON: Data(),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        storage = SelectionStorage(initialRecord: initialRecord)
        providers = ProviderStore(initial: initialProvider)

        let capabilitySessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { [recorder] selection in
                await recorder.record("update:provider:\(selection.llm?.id.uuidString ?? "nil")")
            },
            reset: { [recorder] capability in
                await recorder.record("reset:\(capability.rawValue)")
            }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _, _, _ in Task { throw CancellationError() } },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
            requiresConnection: { _ in false },
            reset: { [recorder] in await recorder.record("chat.reset") }
        )

        let storageClient = StorageSelectionClient(
            apply: { _ in },
            snapshot: { [storage] capability in
                guard capability == .llm else { return nil }
                return await storage.snapshot()
            },
            observe: { [storage] capability, replay in
                guard capability == .llm else {
                    return AsyncStream { $0.finish() }
                }
                return await storage.observe(replay: replay)
            }
        )

        let providerInstances = StorageProviderInstancesClient(
            list: { _ in [] },
            edit: { _ in nil },
            snapshot: { [providers] id in
                await providers.snapshot(id: id)
            },
            kind: { _ in nil }
        )

        client = SelectionClient.live(
            storageSelections: storageClient,
            providerInstances: providerInstances,
            capabilitySessions: capabilitySessions,
            chatClient: chatClient,
            logger: Logger(label: "Test.SelectionClient")
        )
    }

    func currentProvider() async -> ProviderSnapshot? {
        guard let record = await storage.snapshot() else { return nil }
        return await providers.snapshot(id: record.instanceId)
    }

    func updateProvider(_ provider: ProviderSnapshot) async {
        await providers.upsert(provider)
        await storage.update(
            RoleSelectionRecord(
                capability: .llm,
                instanceId: provider.id,
                resourceID: "resource",
                paramsJSON: Data(),
                updatedAt: Date()
            )
        )
    }
}

private actor SelectionStorage {
    private var record: RoleSelectionRecord?
    private var observers: [UUID: AsyncStream<RoleSelectionRecord?>.Continuation] = [:]

    init(initialRecord: RoleSelectionRecord?) {
        self.record = initialRecord
    }

    func snapshot() -> RoleSelectionRecord? {
        record
    }

    func observe(replay: Bool) -> AsyncStream<RoleSelectionRecord?> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            if replay, let record {
                continuation.yield(record)
            }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id: id) }
            }
        }
    }

    func update(_ record: RoleSelectionRecord) {
        self.record = record
        for continuation in observers.values {
            continuation.yield(record)
        }
    }

    private func removeObserver(id: UUID) {
        observers[id] = nil
    }
}

private actor ProviderStore {
    private var providers: [UUID: ProviderSnapshot]

    init(initial: ProviderSnapshot) {
        providers = [initial.id: initial]
    }

    func snapshot(id: UUID) -> ProviderSnapshot? {
        providers[id]
    }

    func upsert(_ provider: ProviderSnapshot) {
        providers[provider.id] = provider
    }
}

private actor CallRecorder {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }
}
