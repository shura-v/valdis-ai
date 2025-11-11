@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class TTSSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesVoicesCoercesSelectionAndApplies() async throws {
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
        store.exhaustivity = .off

        let capturedRequestCount = LockIsolated(0)
        var setupClient = SetupSessionsClient.unimplemented
        setupClient.runListVoices = {
            capturedRequestCount.withValue { $0 += 1 }
            return inventory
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

        let sessionState = SessionState(
            capability: .tts,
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

        await store.receive(
            .response(
                .progress(
                    .init(instanceId: instanceId, isActive: true)
                )
            )
        )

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

        await store.receive(
            .response(
                .progress(
                    .init(instanceId: instanceId, isActive: false)
                )
            )
        ) { state in
            state.isBusy = false
        }

        await store.finish()
        XCTAssertEqual(store.state.languages.sorted(), ["en", "fr"])
        XCTAssertEqual(store.state.voices, voices)
        XCTAssertEqual(store.state.selectedLanguage, "en")
        XCTAssertEqual(store.state.selectedVoiceID, "ava")
        XCTAssertTrue(store.state.isSelectionValid)
        XCTAssertFalse(store.state.isBusy)

        let writes = await selectionRecorder.snapshot()
        XCTAssertTrue(writes.isEmpty)

        XCTAssertEqual(capturedRequestCount.value, 1)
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
            state.isBusy = false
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
        var client = SetupSessionsClient.unimplemented
        client.runListVoices = { [] }
        store.dependencies.setupSessions = client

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
            state.isBusy = true
        }

        await store.receive(.validateSelection)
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
