@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class WhisperSelectionFeatureTests: XCTestCase {
    func testInventoryAppliesDefaultAndValidatesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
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
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop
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
                },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )

        let record = RoleSelectionRecord(
            capability: .stt,
            instanceId: instanceId,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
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

        let sessionState = SessionState(
            capability: .stt,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil,
            inventory: support.supportedModels.map {
                CapabilityInventoryItem.sttModel(
                    id: $0,
                    isDefault: $0 == support.defaultModel
                )
            }
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(.response(.supportLoaded(instanceId, .init(value: support)))) { state in
            state.modelSupport = support
            state.isLoadingSupport = false
            state.errorMessage = nil
            state.selectedModel = support.defaultModel
            state.pendingAutoApplyDefault = false
        }

        await store.receive(.applySelection)
        await store.receive(.validateSelection)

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

    func testSessionInventoryHydratesModelSupport() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "medium"])
        let inventory = support.supportedModels.map {
            CapabilityInventoryItem.sttModel(id: $0, isDefault: $0 == support.defaultModel)
        }
        var initialState = WhisperSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            selectedModel: "base",
            isSelectionValid: true
        )
        initialState.modelSupport = .empty

        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .stt,
                instanceId: instanceId,
                resourceID: "base",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )
        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = "base"
            state.isSelectionValid = false
            state.isLoadingSupport = true
        }

        let sessionState = SessionState(
            capability: .stt,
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
                .supportLoaded(
                    instanceId,
                    .init(value: support)
                )
            )
        ) { state in
            state.modelSupport = support
            state.isLoadingSupport = false
            state.errorMessage = nil
        }

        await store.receive(.validateSelection)
    }

    func testModelSupportReplayedWhenEntryArrivesLater() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "medium"])
        let inventory = support.supportedModels.map {
            CapabilityInventoryItem.sttModel(id: $0, isDefault: $0 == support.defaultModel)
        }

        let store = TestStore(initialState: WhisperSelectionFeature.State()) {
            WhisperSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let sessionState = SessionState(
            capability: .stt,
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

        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .stt,
                instanceId: instanceId,
                resourceID: "",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.modelSupport = .empty
            state.selectedModel = nil
            state.isSelectionValid = false
            state.isLoadingSupport = false
            state.pendingAutoApplyDefault = true
            state.errorMessage = nil
            state.statusText = "Idle"
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .supportLoaded(
                    instanceId,
                    .init(value: support)
                )
            )
        ) { state in
            state.modelSupport = support
            state.isLoadingSupport = false
            state.errorMessage = nil
        }

        await store.finish()
    }

    func testCapabilityEntryAndSessionUpdates() async {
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

        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop

        let record = RoleSelectionRecord(
            capability: .stt,
            instanceId: instanceId,
            resourceID: "medium",
            paramsJSON: Data(),
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )
        let sessionState = SessionState(
            capability: .stt,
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
            state.installedSize = 0
            state.isSelectionValid = false
            state.isLoadingSupport = false
            state.errorMessage = nil
            state.statusText = "Idle"
            state.pendingAutoApplyDefault = false
        }
        await store.receive(.validateSelection)
    }

    func testSessionFailureSurfacesErrorFromRefresh() async {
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
        initialState.provider = provider
        initialState.isLoadingSupport = true

        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop
        store.dependencies.setupSessions = .unimplemented

        let failure = SessionFailure(
            reason: .networkLost,
            message: "Whisper probe failed.",
            occurredAt: Date()
        )
        let sessionState = SessionState(
            capability: .stt,
            connectionId: UUID(),
            provider: provider,
            phase: .failed,
            lastTransitionAt: Date(),
            failure: failure
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(
            .response(
                .failed(
                    instanceId,
                    .init(message: failure.displayMessage)
                )
            )
        ) { state in
            state.errorMessage = failure.displayMessage
            state.isLoadingSupport = false
        }
    }

    func testRefreshModelSupportTriggersCapabilityUpdate() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )

        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .stt,
                instanceId: instanceId,
                resourceID: "",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: WhisperSelectionFeature.State()) {
            WhisperSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
        capabilityClient.refreshInventory = { capability in
            refreshCalls.withValue { $0.append(capability) }
        }
        store.dependencies.capabilitySessions = capabilityClient
        store.dependencies.storageClient = .testNoop

        await store.send(.capabilityEntryUpdated(entry)) { state in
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

        let connectingState = SessionState(
            capability: .stt,
            connectionId: nil,
            provider: provider,
            phase: .connecting,
            lastTransitionAt: Date(),
            failure: nil
        )

        await store.send(.sessionStateUpdated(connectingState)) { state in
            state.sessionState = connectingState
        }

        await store.send(.refreshModelSupport) { state in
            state.errorMessage = nil
            state.isLoadingSupport = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))
        await store.receive(.response(.progress(instanceId, .init(isActive: false)))) { state in
            state.isLoadingSupport = false
        }

        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.stt])
    }

    func testRefreshModelSupportWhileConnectedWaitsForInventory() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )

        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .stt,
                instanceId: instanceId,
                resourceID: "",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: WhisperSelectionFeature.State()) {
            WhisperSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.storageClient = .testNoop
        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
        capabilityClient.refreshInventory = { capability in
            refreshCalls.withValue { $0.append(capability) }
        }
        store.dependencies.capabilitySessions = capabilityClient

        await store.send(.capabilityEntryUpdated(entry)) { state in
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

        let connectedState = SessionState(
            capability: .stt,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil
        )

        await store.send(.sessionStateUpdated(connectedState)) { state in
            state.sessionState = connectedState
            state.errorMessage = nil
        }

        await store.send(.refreshModelSupport) { state in
            state.errorMessage = nil
            state.isLoadingSupport = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))

        var refreshedState = connectedState
        let inventory = [
            CapabilityInventoryItem.sttModel(id: "whisper-small", isDefault: true)
        ]
        refreshedState.inventory = inventory

        await store.send(.sessionStateUpdated(refreshedState)) { state in
            state.sessionState = refreshedState
        }

        await store.receive(
            .response(
                .supportLoaded(
                    instanceId,
                    .init(value: STTModelSupport(defaultModel: "whisper-small", supportedModels: ["whisper-small"]))
                )
            )
        ) { state in
            state.modelSupport = STTModelSupport(defaultModel: "whisper-small", supportedModels: ["whisper-small"])
            state.isLoadingSupport = false
        }

        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.stt])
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
