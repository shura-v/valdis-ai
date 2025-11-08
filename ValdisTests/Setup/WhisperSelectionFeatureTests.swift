@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class WhisperSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesSupportAppliesDefaultAndValidates() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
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

        let capturedProviders = LockIsolated<[ProviderSnapshot]>([])
        var setupClient = SetupSessionsClient.unimplemented
        setupClient.runLoadModelSupport = { snapshot in
            capturedProviders.withValue { $0.append(snapshot) }
            return support
        }
        setupClient.runDownloadModel = { _, _, _, _ in
            XCTFail("runDownloadModel should not be called in this scenario")
            return modelURL
        }
        store.dependencies.setupSessions = setupClient
        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await selectionRecorder.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: StorageInstallablesClient(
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

        XCTAssertEqual(capturedProviders.value.map(\.id), [provider.id])
    }

    func testTaskObservesSelectionAndSessionStreams() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        var initialState = WhisperSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.modelSupport = STTModelSupport(defaultModel: "small", supportedModels: ["small"])
        initialState.selectedModel = "small"
        initialState.isSelectionValid = true

        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }

        store.dependencies.storageClient = .testNoop

        var capabilitySessions = CapabilitySessionsClient.noop
        let sessionContinuation = LockIsolated<AsyncStream<SessionState>.Continuation?>(nil)
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
            return AsyncStream { continuation in
                sessionContinuation.withValue { $0 = continuation }
            }
        }
        store.dependencies.capabilitySessions = capabilitySessions

        var setupSelection = SetupSelectionClient.testValue
        let selectionContinuation = LockIsolated<AsyncStream<RoleSelectionRecord?>.Continuation?>(nil)
        setupSelection.observeStream = { capability, _ in
            XCTAssertEqual(capability, .stt)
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

        let params = STTParams()
        let paramsData = try XCTUnwrap(params.toData())
        let record = RoleSelectionRecord(
            capability: .stt,
            instanceId: instanceId,
            resourceID: "medium",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        let expectedSnapshot = RoleSelectionSnapshot(
            instanceId: instanceId,
            resourceID: record.resourceID,
            params: params,
            updatedAt: record.updatedAt
        )
        let expectedPayload = WhisperSelectionFeature.InitialPayload(
            instanceId: provider.id,
            provider: provider,
            snapshot: expectedSnapshot
        )
        let sessionState = SessionState(
            capability: .stt,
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
            state.installedSize = 0
            state.isSelectionValid = false
            state.errorMessage = nil
            state.statusText = "Idle"
            state.pendingAutoApplyDefault = false
        }
        await store.receive(.validateSelection)
        await store.receive(
            .response(
                .selectionEvaluated(
                    instanceId,
                    .init(installedSize: 0, isValid: false)
                )
            )
        )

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
