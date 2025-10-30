@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class LLMSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesModelsAndValidatesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: UUID(), kind: .ollama)
        let models = ["llama-3", "mixtral-8x7b"]
        let snapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: instanceId,
            resourceID: models[0],
            params: nil,
            updatedAt: Date()
        )

        let requestRecorder = LLMRequestRecorder()

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }

        store.dependencies.sessions = SessionsClient(
            resolveLLM: { request in
                await requestRecorder.record(request)
                return LLMSession(
                    listModels: {
                        models
                    },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                TTSSession(
                    listVoices: {
                        []
                    }
                )
            },
            resolveSTT: { _ in
                STTSession(
                    loadModelSupport: {
                        .empty
                    },
                    download: { _, _, _ in
                        URL(fileURLWithPath: "/tmp")
                    }
                )
            }
        )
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

        let recordedRequests = await requestRecorder.snapshot()
        XCTAssertEqual(recordedRequests.count, 1)
        XCTAssertEqual(recordedRequests.first?.descriptor.id, provider.id)
    }

    func testSelectModelPersistsSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: UUID(), kind: .ollama)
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
            selections: StorageSelectionClient(apply: { write in
                await selectionRecorder.record(write)
            }),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )
        store.dependencies.sessions = SessionsClient(
            resolveLLM: { _ in
                LLMSession(
                    listModels: {
                        models
                    },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                TTSSession(
                    listVoices: {
                        []
                    }
                )
            },
            resolveSTT: { _ in
                STTSession(
                    loadModelSupport: {
                        .empty
                    },
                    download: { _, _, _ in
                        URL(fileURLWithPath: "/tmp")
                    }
                )
            }
        )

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
}

private actor LLMRequestRecorder {
    private var requests: [LLMSessionRequest] = []

    func record(_ request: LLMSessionRequest) {
        requests.append(request)
    }

    func snapshot() -> [LLMSessionRequest] {
        requests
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
