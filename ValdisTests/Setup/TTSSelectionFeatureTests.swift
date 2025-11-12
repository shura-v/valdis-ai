@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class TTSSelectionFeatureTests: XCTestCase {
    func testInventoryHydratesVoicesAndAppliesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let voices: [TTSVoice] = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "emma", name: "Emma", language: "en-GB"),
            TTSVoice(id: "louise", name: "Louise", language: "fr-FR")
        ]
        let selectionRecorder = SelectionWriteRecorder()
        let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = .noop
        store.dependencies.setupSessions = .unimplemented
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

        let paramsData = TTSParams(voiceID: "ava").toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: paramsData,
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
            state.voices = []
            state.languages = []
            state.selectedLanguage = "en"
            state.selectedVoiceID = "ava"
            state.isBusy = true
            state.isSelectionValid = true
            state.error = nil
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: true)
                )
            )
        )

        let sessionState = SessionState(
            capability: .tts,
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
                .languagesUpdated(
                    .init(instanceId: instanceId, codes: ["en", "fr"])
                )
            )
        ) { state in
            state.languages = ["en", "fr"]
        }

        await store.receive(
            .response(
                .voicesUpdated(
                    .init(instanceId: instanceId, items: voices)
                )
            )
        ) { state in
            state.voices = voices
            state.isSelectionValid = true
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: true)
                )
            )
        )
        XCTAssertFalse(store.state.isBusy)

        await store.finish()
        XCTAssertEqual(store.state.languages.sorted(), ["en", "fr"])
        XCTAssertEqual(store.state.voices, voices)
        XCTAssertEqual(store.state.selectedLanguage, "en")
        XCTAssertEqual(store.state.selectedVoiceID, "ava")
        XCTAssertTrue(store.state.isSelectionValid)
        XCTAssertFalse(store.state.isBusy)

        let writes = await selectionRecorder.snapshot()
        XCTAssertTrue(writes.isEmpty)
    }

    func testSessionInventoryHydratesVoices() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let voices = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "emma", name: "Emma", language: "en-GB")
        ]
        let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }

        var initialState = TTSSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            selectedLanguage: "en",
            selectedVoiceID: "ava",
            isSelectionValid: true
        )
        initialState.voices = []
        initialState.languages = []

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let paramsData = TTSParams(voiceID: "ava").toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: paramsData,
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
            state.selectedLanguage = "en"
            state.selectedVoiceID = "ava"
            state.isSelectionValid = true
            state.isBusy = true
        }

        let sessionState = SessionState(
            capability: .tts,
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
                .languagesUpdated(
                    .init(instanceId: instanceId, codes: ["en"])
                )
            )
        ) { state in
            state.languages = ["en"]
        }

        await store.receive(
            .response(
                .voicesUpdated(
                    .init(instanceId: instanceId, items: voices)
                )
            )
        ) { state in
            state.voices = voices
            state.isBusy = false
            state.isSelectionValid = true
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)
    }

    func testVoicesReplayedWhenEntryArrivesLater() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let voices = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "liam", name: "Liam", language: "en-GB")
        ]
        let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let sessionState = SessionState(
            capability: .tts,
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

        let paramsData = TTSParams(voiceID: "ava").toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: paramsData,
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
            state.voices = []
            state.languages = []
            state.selectedLanguage = "en"
            state.selectedVoiceID = "ava"
            state.isBusy = true
            state.isSelectionValid = true
            state.error = nil
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .languagesUpdated(
                    .init(instanceId: instanceId, codes: ["en"])
                )
            )
        ) { state in
            state.languages = ["en"]
        }

        await store.receive(
            .response(
                .voicesUpdated(
                    .init(instanceId: instanceId, items: voices)
                )
            )
        ) { state in
            state.voices = voices
            state.isBusy = false
            state.isSelectionValid = true
        }

        await store.finish()
    }

    func testCapabilityEntryAndSessionUpdates() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let existingVoice = TTSVoice(id: "ava", name: "Ava", language: "en")

        var initialState = TTSSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.voices = [existingVoice]
        initialState.languages = ["en"]
        initialState.selectedLanguage = "en"
        initialState.selectedVoiceID = existingVoice.id
        initialState.isSelectionValid = true

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }

        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop

        let params = TTSParams(voiceID: existingVoice.id)
        let paramsData = params.toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 3_000)
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )
        let sessionState = SessionState(
            capability: .tts,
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
            state.selectedLanguage = record.resourceID
            state.selectedVoiceID = params.voiceID
            state.isSelectionValid = true
            state.error = nil
            state.isBusy = false
        }

        await store.receive(.validateSelection)
    }

    func testSessionFailureSurfacesVoiceError() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )

        var initialState = TTSSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.provider = provider
        initialState.isBusy = true

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.setupSessions = .unimplemented
        store.dependencies.capabilitySessions = .noop

        let failure = SessionFailure(
            reason: .networkLost,
            message: "Voice refresh failed.",
            occurredAt: Date()
        )
        let sessionState = SessionState(
            capability: .tts,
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
                    .init(instanceId: instanceId, message: failure.displayMessage)
                )
            )
        ) { state in
            state.error = failure.displayMessage
            state.isBusy = false
        }
    }

    func testRefreshVoicesTriggersCapabilityUpdate() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .tts,
                instanceId: instanceId,
                resourceID: "en",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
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
            state.voices = []
            state.languages = []
            state.selectedLanguage = "en"
            state.selectedVoiceID = nil
            state.isSelectionValid = false
            state.isBusy = true
        }

        await store.receive(.validateSelection)

        let connectingState = SessionState(
            capability: .tts,
            connectionId: nil,
            provider: provider,
            phase: .connecting,
            lastTransitionAt: Date(),
            failure: nil
        )
        await store.send(.sessionStateUpdated(connectingState)) { state in
            state.sessionState = connectingState
        }

        await store.send(.refreshVoices) { state in
            state.error = nil
            state.isBusy = true
        }

        await store.receive(.response(.progress(.init(instanceId: instanceId, isActive: true))))
        await store.receive(.response(.progress(.init(instanceId: instanceId, isActive: false)))) { state in
            state.isBusy = false
        }

        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.tts])
    }

    func testRefreshVoicesWhileConnectedWaitsForInventory() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none
        )
        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .tts,
                instanceId: instanceId,
                resourceID: "en",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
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
            state.voices = []
            state.languages = []
            state.selectedLanguage = "en"
            state.selectedVoiceID = nil
            state.isSelectionValid = false
            state.isBusy = true
        }

        await store.receive(.validateSelection)

        let connectedState = SessionState(
            capability: .tts,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
            failure: nil
        )

        await store.send(.sessionStateUpdated(connectedState)) { state in
            state.sessionState = connectedState
            state.error = nil
        }

        await store.send(.refreshVoices) { state in
            state.error = nil
            state.isBusy = true
        }

        await store.receive(.response(.progress(.init(instanceId: instanceId, isActive: true))))
        await store.receive(.response(.progress(.init(instanceId: instanceId, isActive: false)))) { state in
            state.isBusy = false
        }

        var refreshedState = connectedState
        let voices = [
            TTSVoice(id: "en-US-1", name: "English Voice", language: "en-US")
        ]
        refreshedState.inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }

        await store.send(.sessionStateUpdated(refreshedState)) { state in
            state.sessionState = refreshedState
        }

        await store.receive(
            .response(
                .voicesUpdated(
                    .init(instanceId: instanceId, items: voices)
                )
            )
        ) { state in
            state.languages = ["en"]
            state.voices = voices
            state.isBusy = false
        }

        await store.receive(.validateSelection)
        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.tts])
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
