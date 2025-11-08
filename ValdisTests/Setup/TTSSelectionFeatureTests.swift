@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class TTSSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesVoicesCoercesSelectionAndApplies() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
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

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
        }

        let capturedRequests = LockIsolated<[(ProviderSnapshot, Bool)]>([])
        var setupClient = SetupSessionsClient.unimplemented
        setupClient.runListVoices = { snapshot, force in
            capturedRequests.withValue { $0.append((snapshot, force)) }
            return voices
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

        let payload = TTSSelectionFeature.InitialPayload(
            instanceId: instanceId,
            provider: provider,
            snapshot: nil
        )

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.voices = []
            state.languages = []
            state.selectedLanguage = nil
            state.selectedVoiceID = nil
            state.isBusy = true
            state.isSelectionValid = false
            state.error = nil
        }

        await store.receive(.validateSelection)
        XCTAssertFalse(store.state.isSelectionValid)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: false)
                )
            )
        )
        XCTAssertFalse(store.state.isSelectionValid)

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
            state.selectedLanguage = "en"
            state.selectedVoiceID = "ava"
            state.isSelectionValid = true
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(.applySelection)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: true)
                )
            )
        )
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(
            .response(
                .progress(
                    .init(instanceId: instanceId, isActive: false)
                )
            )
        ) { state in
            state.isBusy = false
        }

        await store.receive(
            .response(
                .languagePersisted(
                    .init(instanceId: instanceId, code: "en")
                )
            )
        )
        XCTAssertEqual(store.state.selectedLanguage, "en")

        await store.receive(
            .response(
                .voicePersisted(
                    .init(instanceId: instanceId, id: "ava")
                )
            )
        )
        XCTAssertEqual(store.state.selectedVoiceID, "ava")
        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .tts)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, "en")
        XCTAssertEqual(write.params, .ttsVoice(TTSParams(voiceID: "ava")))
        XCTAssertFalse(write.clearParams)

        let requests = capturedRequests.value
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.0.id, provider.id)
        XCTAssertEqual(requests.first?.1, false)
    }

    func testTaskObservesSelectionAndSessionStreams() async throws {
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

        store.dependencies.storageClient = .testNoop

        var capabilitySessions = CapabilitySessionsClient.noop
        let sessionContinuation = LockIsolated<AsyncStream<SessionState>.Continuation?>(nil)
        capabilitySessions.observeStream = { capability, _ in
            XCTAssertEqual(capability, .tts)
            return AsyncStream { continuation in
                sessionContinuation.withValue { $0 = continuation }
            }
        }
        store.dependencies.capabilitySessions = capabilitySessions

        var setupSelection = SetupSelectionClient.testValue
        let selectionContinuation = LockIsolated<AsyncStream<RoleSelectionRecord?>.Continuation?>(nil)
        setupSelection.observeStream = { capability, _ in
            XCTAssertEqual(capability, .tts)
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

        let params = TTSParams(voiceID: existingVoice.id)
        let paramsData = try XCTUnwrap(params.toData())
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "en",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 3_000)
        )
        let expectedSnapshot = RoleSelectionSnapshot(
            instanceId: instanceId,
            resourceID: record.resourceID,
            params: params,
            updatedAt: record.updatedAt
        )
        let expectedPayload = TTSSelectionFeature.InitialPayload(
            instanceId: provider.id,
            provider: provider,
            snapshot: expectedSnapshot
        )
        let sessionState = SessionState(
            capability: .tts,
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
            state.selectedLanguage = record.resourceID
            state.selectedVoiceID = params.voiceID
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
