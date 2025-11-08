@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class LLMSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesModelsAndValidatesSelection() async throws {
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
        let snapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: instanceId,
            resourceID: models[0],
            params: nil,
            updatedAt: Date()
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }

        let capturedProviders = LockIsolated<[ProviderSnapshot]>([])
        var client = SetupSessionsClient.unimplemented
        client.runListModels = { providerSnapshot, forceRefresh in
            capturedProviders.withValue { $0.append(providerSnapshot) }
            XCTAssertFalse(forceRefresh)
            return models
        }
        store.dependencies.setupSessions = client
        store.dependencies.storageClient = .testNoop

        let payload = LLMSelectionFeature.InitialPayload(
            instanceId: instanceId,
            provider: provider,
            snapshot: snapshot
        )

        await store.send(.loadInitial(payload)) { state in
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

        await store.receive(.response(.modelsLoaded(instanceId, .init(models: models)))) { state in
            state.models = models
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: false))))
        await store.finish()

        XCTAssertEqual(capturedProviders.value.map(\.id), [provider.id])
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
        let selectionRecorder = SelectionWriteRecorder()

        let store = TestStore(
            initialState: LLMSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                models: models,
                selectedModel: models[0],
                isLoading: false,
                isSelectionValid: true,
                lastPersistedModel: models[0]
            )
        ) {
            LLMSelectionFeature()
        }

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
        ) { state in
            state.selectedModel = models[1]
            state.lastPersistedModel = models[1]
            state.pendingSelection = nil
            state.missingPreviouslySelectedModel = nil
        }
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

    func testTaskObservesSelectionAndSessionStreams() async throws {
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
            models: ["cached"],
            selectedModel: "cached",
            isLoading: false,
            isSelectionValid: true,
            lastPersistedModel: "cached"
        )
        initialState.missingPreviouslySelectedModel = nil

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }

        store.dependencies.storageClient = .testNoop

        var capabilitySessions = CapabilitySessionsClient.noop
        let sessionContinuation = LockIsolated<AsyncStream<SessionState>.Continuation?>(nil)
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .llm)
            return AsyncStream { continuation in
                sessionContinuation.withValue { $0 = continuation }
            }
        }
        store.dependencies.capabilitySessions = capabilitySessions

        var setupSelection = SetupSelectionClient.testValue
        let selectionContinuation = LockIsolated<AsyncStream<RoleSelectionRecord?>.Continuation?>(nil)
        setupSelection.observeStream = { capability, _ in
            XCTAssertEqual(capability, .llm)
            return AsyncStream { continuation in
                selectionContinuation.withValue { $0 = continuation }
            }
        }
        setupSelection.providerSnapshot = { id in
            XCTAssertEqual(id, instanceId)
            return provider
        }
        store.dependencies.setupSelection = setupSelection
        store.dependencies.setupSessions = .unimplemented

        let params = LLMParams(maxContextMessages: 64)
        let paramsData = try XCTUnwrap(params.toData())
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama-3",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 1_234)
        )
        let expectedSnapshot = RoleSelectionSnapshot(
            instanceId: instanceId,
            resourceID: record.resourceID,
            params: params,
            updatedAt: record.updatedAt
        )
        let expectedPayload = LLMSelectionFeature.InitialPayload(
            instanceId: provider.id,
            provider: provider,
            snapshot: expectedSnapshot
        )
        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(timeIntervalSince1970: 0),
            failure: nil
        )

        await store.send(.task)

        let sessionStream = try XCTUnwrap(sessionContinuation.value)
        sessionStream.yield(sessionState)

        await store.receive(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        let selectionStream = try XCTUnwrap(selectionContinuation.value)
        selectionStream.yield(record)

        await store.receive(.loadInitial(expectedPayload)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isSelectionValid = true
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        sessionStream.finish()
        selectionStream.finish()
        await store.finish()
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
