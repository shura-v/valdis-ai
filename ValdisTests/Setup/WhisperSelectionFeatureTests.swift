@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class WhisperSelectionFeatureTests: XCTestCase {
    func testReadyLocalSelectionIsMergedWithRemoteCatalogWithoutDuplicates() {
        var state = WhisperSelectionFeature.State()
        state.modelSupport = STTModelSupport(
            defaultModel: "remote-model",
            supportedModels: ["remote-model"]
        )
        state.selectedModel = "local-model"
        state.selectedResourceHealth = .ready

        XCTAssertEqual(state.supportedModels, ["local-model", "remote-model"])
        XCTAssertFalse(state.invalidSelection)

        state.modelSupport.supportedModels.insert("local-model", at: 0)
        XCTAssertEqual(state.supportedModels, ["local-model", "remote-model"])
    }

    func testOnlyConfirmedUnavailableHealthMarksSelectionUnavailable() {
        var state = WhisperSelectionFeature.State()
        state.selectedModel = "remote-model"
        state.modelSupport = STTModelSupport(
            defaultModel: "remote-model",
            supportedModels: ["remote-model"]
        )

        state.selectedResourceHealth = nil
        XCTAssertFalse(state.invalidSelection)

        state.selectedResourceHealth = .requiresProvisioning
        XCTAssertFalse(state.invalidSelection)
        XCTAssertFalse(state.isSelectionValid)
        XCTAssertTrue(state.supportedModels.contains("remote-model"))

        state.selectedResourceHealth = .unavailable
        XCTAssertTrue(state.invalidSelection)
    }

    func testUnavailableSelectionDoesNotStartDownload() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        let initialState = WhisperSelectionFeature.State(
            instanceId: provider.id,
            provider: provider,
            selectedModel: "removed-model",
            selectedResourceHealth: .unavailable
        )
        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }

        await store.send(.downloadModel)
        await store.finish()
    }

    func testCatalogFailurePreservesSelectedLocalReadiness() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        let catalogFailure = AppError(code: .network(.unreachable))
        let sessionState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .connected,
            failure: nil,
            selectedResourceHealth: .ready,
            catalogFailure: catalogFailure
        )
        let initialState = WhisperSelectionFeature.State(
            instanceId: provider.id,
            provider: provider,
            selectedModel: "local-model",
            selectedResourceHealth: .ready,
            isSelectionValid: true
        )
        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
            state.catalogErrorMessage = catalogFailure.userFacingMessage
        }
        await store.finish()
    }

    func testInstallableChangeRefreshesSelectedModelHealth() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none
        )
        let updates = AsyncStream<[InstallableResourceSnapshot]>.makeStream()
        let refreshCalls = LockIsolated(0)
        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.refreshSttHealth = {
            refreshCalls.withValue { $0 += 1 }
        }
        var storageClient = StorageClient.testNoop
        storageClient.installables.observe = { _, _ in updates.stream }

        let initialState = WhisperSelectionFeature.State(
            instanceId: provider.id,
            provider: provider,
            selectedModel: "local-model",
            selectedResourceHealth: .ready,
            isSelectionValid: true
        )
        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        }
        store.dependencies.capabilitySessions = capabilitySessions
        store.dependencies.storageClient = storageClient

        await store.send(.task)
        updates.continuation.yield([])

        await store.receive(.installablesChanged)
        await store.receive(
            .response(
                .selectionEvaluated(
                    provider.id,
                    .init(modelID: "local-model", installedSize: 0, isComplete: false)
                )
            )
        ) { state in
            state.selectedResourceHealth = nil
            state.isSelectionValid = false
            state.statusText = "Idle"
        }
        XCTAssertEqual(refreshCalls.value, 1)

        updates.continuation.finish()
        await store.finish()
    }

    func testLanguageOptionsKeepWhisperChineseLabelGeneric() {
        let chinese = WhisperSelectionFeature.makeLanguageOptions().first(where: { $0.code == "zh" })
        XCTAssertEqual(chinese?.label, "Chinese")
    }

    func testAppleVoiceDisambiguationUsesFullLocaleLabel() {
        XCTAssertEqual(
            AppLanguage.appleTTSDisambiguationLabel(for: "en-US", locale: Locale(identifier: "en_US")),
            "English - United States"
        )
    }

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
                    if resourceID == "small" {
                        return modelURL
                    }
                    return nil
                },
                snapshot: { _, _, _ in nil },
                markIncomplete: { _, _, _, _ in },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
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
                        modelID: nil,
                        installedSize: 0,
                        isComplete: false
                    )
                )
            )
        )
        XCTAssertEqual(store.state.installedSize, 0)
        XCTAssertFalse(store.state.isSelectionValid)

        let sessionState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .connected,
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
            state.selectedModel = "small"
            state.pendingAutoApplyDefault = false
        }

        await store.receive(.applySelection)
        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .selectionEvaluated(
                    instanceId,
                    .init(
                        modelID: "small",
                        installedSize: expectedSize,
                        isComplete: false
                    )
                )
            )
        ) { state in
            state.installedSize = expectedSize
            state.isSelectionValid = false
            state.statusText = "Idle"
        }
        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .stt)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, "small")
        if case let .stt(params) = write.params {
            XCTAssertEqual(params, STTParams())
        } else {
            XCTFail("Expected STT params in selection write")
        }
        XCTAssertFalse(write.clearParams)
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
            provider: provider,
            phase: .connected,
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
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let sessionState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .connected,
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
            provider: provider,
            phase: .connected,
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

        let failure = SessionFailure(
            reason: .networkLost,
            message: "An error occurred while downloading.",
            occurredAt: Date()
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: provider,
            phase: .failed,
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
            state.errorMessage = "An error occurred while downloading."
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
            provider: provider,
            phase: .connecting,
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

    func testReloadAppliesCatalogWithUnchangedProviderAndPhase() async {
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
            provider: provider,
            phase: .connected,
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
