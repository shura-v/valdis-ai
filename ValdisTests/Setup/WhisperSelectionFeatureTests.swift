@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class WhisperSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesSupportAppliesDefaultAndValidates() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: UUID(), kind: .whisper)
        let support = STTModelSupport(defaultModel: "small", supportedModels: ["small", "medium"])
        let selectionRecorder = SelectionWriteRecorder()

        let modelURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("whisper-\(UUID().uuidString)")
        try Data(repeating: 1, count: 16).write(to: modelURL)
        let expectedSize = modelURL.size()
        defer { try? FileManager.default.removeItem(at: modelURL) }

        let store = TestStore(initialState: WhisperSelectionFeature.State()) {
            WhisperSelectionFeature()
        }

        store.dependencies.workflowSessions = WorkflowSessionsClient(
            resolveLLM: { _ in
                WorkflowLLMSession(
                    listModels: {
                        []
                    },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                WorkflowTTSSession(
                    listVoices: {
                        []
                    }
                )
            },
            resolveSTT: { request in
                XCTAssertEqual(request.descriptor.id, provider.id)
                return WorkflowSTTSession(
                    loadModelSupport: {
                        support
                    },
                    download: { _, _, _ in
                        modelURL
                    }
                )
            }
        )
        store.dependencies.workflowStorage = WorkflowStorageClient(
            selections: WorkflowSelectionClient(apply: { write in
                await selectionRecorder.record(write)
            }),
            providerInstances: .unimplemented,
            installables: WorkflowInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { capability, kind, resourceID in
                    XCTAssertEqual(capability, .stt)
                    XCTAssertEqual(kind, provider.kind)
                    if resourceID == support.defaultModel {
                        return modelURL
                    }
                    return nil
                }
            ),
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )

        let payload = WhisperSelectionFeature.InitialPayload(
            instanceId: instanceId,
            provider: provider,
            snapshot: nil
        )

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.modelSupport = .empty
            state.selectedModel = nil
            state.isSelectionValid = false
            state.isLoadingSupport = true
            state.pendingAutoApplyDefault = true
            state.errorMessage = nil
            state.statusText = "Idle"
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .selectionEvaluated(
                    instanceId,
                    .init(
                        installedSize: 0,
                        isValid: false
                    )
                )
            )
        )
        XCTAssertEqual(store.state.installedSize, 0)
        XCTAssertFalse(store.state.isSelectionValid)

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))

        await store.receive(.response(.supportLoaded(instanceId, .init(value: support)))) { state in
            state.modelSupport = support
            state.isLoadingSupport = false
            state.errorMessage = nil
            state.selectedModel = support.defaultModel
            state.pendingAutoApplyDefault = false
        }

        await store.receive(.applySelection)

        await store.receive(.validateSelection)

        await store.receive(.response(.progress(instanceId, .init(isActive: false))))

        await store.receive(
            .response(
                .selectionEvaluated(
                    instanceId,
                    .init(
                        installedSize: expectedSize,
                        isValid: true
                    )
                )
            )
        ) { state in
            state.installedSize = expectedSize
            state.isSelectionValid = true
            state.statusText = "Idle"
        }
        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .stt)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, support.defaultModel)
        XCTAssertEqual(write.params, .none)
        XCTAssertTrue(write.clearParams)
    }
}

private actor SelectionWriteRecorder {
    private var writes: [WorkflowSelectionWrite] = []

    func record(_ write: WorkflowSelectionWrite) {
        writes.append(write)
    }

    func snapshot() -> [WorkflowSelectionWrite] {
        writes
    }
}
