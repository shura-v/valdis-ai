@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class LLMSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesModelsAndValidatesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: models[0],
            paramsJSON: Data(),
            updatedAt: Date()
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off

        let capturedRequests = LockIsolated<[Bool]>([])
        var client = SetupSessionsClient.unimplemented
        client.runListModels = { forceRefresh in
            capturedRequests.withValue { $0.append(forceRefresh) }
            XCTAssertFalse(forceRefresh)
            return inventory
        }
        store.dependencies.setupSessions = client
        store.dependencies.storageClient = .testNoop

        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.models = []
            state.selectedModel = models[0]
            state.lastPersistedModel = models[0]
            state.isLoading = true
            state.isSelectionValid = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = false
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))

        await store.receive(.response(.modelsLoaded(instanceId, .init(models: inventory)))) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: false))))
        await store.finish()

        XCTAssertEqual(capturedRequests.value, [false])
    }

    func testSelectModelPersistsSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        let selectionRecorder = SelectionWriteRecorder()

        let store = TestStore(
            initialState: LLMSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                models: inventory,
                selectedModel: models[0],
                isLoading: false,
                isSelectionValid: true,
                lastPersistedModel: models[0]
            )
        ) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off

        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await selectionRecorder.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )
        store.dependencies.setupSessions = .unimplemented

        await store.send(.selectModel(models[1])) { state in
            state.selectedModel = models[1]
            state.pendingSelection = models[1]
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(
            .response(
                .selectionPersisted(
                    instanceId,
                    .init(modelId: models[1])
                )
            )
        )
        XCTAssertEqual(store.state.selectedModel, models[1])
        XCTAssertEqual(store.state.lastPersistedModel, models[1])
        XCTAssertNil(store.state.pendingSelection)
        XCTAssertNil(store.state.missingPreviouslySelectedModel)

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .llm)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, models[1])
        XCTAssertEqual(write.params, .none)
        XCTAssertTrue(write.clearParams)
    }

    func testCapabilityEntryAndSessionUpdates() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .none
        )
        var initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: nil,
            models: [.llmModel(id: "cached")],
            selectedModel: "cached",
            isLoading: false,
            isSelectionValid: true,
            lastPersistedModel: "cached"
        )
        initialState.missingPreviouslySelectedModel = nil

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }

        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        var setupClient = SetupSessionsClient.unimplemented
        setupClient.runListModels = { _ in [] }
        store.dependencies.setupSessions = setupClient

        let params = LLMParams(maxContextMessages: 64)
        let paramsData = params.toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama-3",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 1_234)
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )
        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(timeIntervalSince1970: 0),
            failure: nil
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isSelectionValid = true
            state.isLoading = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection)
    }

    func testSessionInventoryHydratesModels() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        var initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            selectedModel: models[0],
            isSelectionValid: true,
            lastPersistedModel: models[0]
        )
        initialState.models = []

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.storageClient = .testNoop

        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: models[0],
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = models[0]
            state.lastPersistedModel = models[0]
            state.isSelectionValid = true
            state.isLoading = false
        }

        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil,
            inventory: inventory
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(
            .response(
                .modelsLoaded(
                    instanceId,
                    .init(models: inventory)
                )
            )
        ) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)
    }
}

private actor SelectionWriteRecorder {
    private var writes: [StorageSelectionWrite] = []

    func record(_ write: StorageSelectionWrite) {
        writes.append(write)
    }

    func snapshot() -> [StorageSelectionWrite] {
        writes
    }
}
