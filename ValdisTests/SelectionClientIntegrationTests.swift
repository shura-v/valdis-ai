import XCTest
import Logging
@testable import Valdis

final class SelectionClientIntegrationTests: XCTestCase {
    func testStorageSelectionPropagation() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        // Seed provider + selection so bootstrap isn't needed.
        let providerId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .ollama,
            baseURL: "http://localhost:11434"
        )
        await storage.applySelection(
            capability: .llm,
            providerKind: .ollama,
            instanceId: providerId
        )

        let recorder = IntegrationCapabilitySessionsRecorder()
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
            updateSelection: { _ in },
            updateCapabilitySelection: { capability, record in
                await recorder.recordUpdate(capability: capability, record: record)
            },
            reset: { _ in }
        )

        let client = SelectionClient.live(
            storageSelections: storageClient.selections,
            capabilitySessions: capabilitySessions,
            logger: Logger(label: "Test.SelectionClientIntegration")
        )

        let stream = await client.stream()
        var iterator = stream.makeAsyncIterator()

        // Consume initial replay values (nil for non-LLM capabilities).
        _ = try await iterator.next()
        _ = try await iterator.next()
        _ = try await iterator.next()

        // Update selection and expect propagation.
        await storage.applySelection(
            capability: .llm,
            providerKind: .ollama,
            instanceId: providerId
        )

        guard let event = try await iterator.next() else {
            XCTFail("Expected selection event")
            return
        }
        if case let .selectionApplied(capability, record) = event {
            XCTAssertEqual(capability, .llm)
            XCTAssertEqual(record?.instanceId, providerId)
        } else {
            XCTFail("Unexpected event \(event)")
        }

        let recorded = await recorder.entries()
        XCTAssertTrue(recorded.contains(where: { $0.contains(providerId.uuidString) }))
    }
}

private actor IntegrationCapabilitySessionsRecorder {
    private var values: [String] = []

    func recordUpdate(capability: Capability, record: RoleSelectionRecord?) {
        values.append("update:\(capability.rawValue):\(record?.instanceId.uuidString ?? "nil")")
    }

    func entries() -> [String] {
        values
    }
}
