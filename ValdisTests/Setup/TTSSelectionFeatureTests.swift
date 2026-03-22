@testable import Valdis
import ComposableArchitecture
import TTSKit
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
            lastResource: .init(snapshot: { _ in nil })
        )

        let paramsData = TTSParams(voiceID: "ava").toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "ava",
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
            state.selectedVoiceID = "ava"
            state.isBusy = true
            state.isSelectionValid = false
            state.error = nil
        }

        await store.receive(.validateSelection)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: false)
                )
            )
        )

        let sessionState = SessionState(
            capability: .tts,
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
        XCTAssertEqual(store.state.voices, voices)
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
            languageCode: "en",
            selectedVoiceID: "ava",
            isSelectionValid: true
        )
        initialState.voices = []

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let paramsData = TTSParams(voiceID: "ava").toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: "ava",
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
            state.selectedVoiceID = "ava"
            state.isSelectionValid = false
            state.isBusy = true
            state.error = #"Language "en" has no installed voices."#
        }

        let sessionState = SessionState(
            capability: .tts,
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
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let sessionState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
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
            resourceID: "ava",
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
            state.selectedVoiceID = "ava"
            state.isBusy = true
            state.isSelectionValid = false
            state.error = nil
        }

        await store.receive(.validateSelection)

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

    func testTtsKitModelReadyWhenInstalledAndSessionConnected() {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let sessionState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let state = TTSSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            sessionState: sessionState,
            installedSize: 1_024,
            isSelectionComplete: true
        )

        XCTAssertTrue(state.isModelInstalled)
        XCTAssertTrue(state.isModelReady)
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
        initialState.languageCode = "en"
        initialState.selectedVoiceID = existingVoice.id
        initialState.isSelectionValid = true

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }

        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let params = TTSParams(voiceID: existingVoice.id)
        let paramsData = params.toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: existingVoice.id,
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
            state.selectedVoiceID = params.voiceID
            state.isSelectionValid = true
            state.error = nil
            state.isBusy = false
        }

        await store.receive(.validateSelection)
    }

    func testGenericChineseIncludesBothChineseVoiceVariants() {
        var state = TTSSelectionFeature.State()
        state.languageCode = "zh"
        state.voices = [
            TTSVoice(id: "cn", name: "Tingting", language: "zh-CN"),
            TTSVoice(id: "tw", name: "Mei-Jia", language: "zh-TW")
        ]

        XCTAssertEqual(state.voicesForSelectedLanguage.map(\.id), ["cn", "tw"])
        XCTAssertNil(state.unsupportedLanguageError)
    }

    func testGenericChineseDoesNotMarkChineseVoiceAsMismatch() {
        var state = TTSSelectionFeature.State()
        state.languageCode = "zh"
        state.selectedVoiceID = "cn"
        state.voices = [
            TTSVoice(id: "cn", name: "Tingting", language: "zh-CN"),
            TTSVoice(id: "tw", name: "Mei-Jia", language: "zh-TW")
        ]

        XCTAssertNil(state.languageMismatchMessage)
    }

    func testMismatchMessageUsesReadableLanguageLabels() {
        var state = TTSSelectionFeature.State()
        state.languageCode = "en"
        state.selectedVoiceID = "fr"
        state.voices = [
            TTSVoice(id: "fr", name: "Thomas", language: "fr-FR")
        ]

        XCTAssertEqual(
            state.languageMismatchMessage,
            "Voice language French does not match English"
        )
    }

    func testTtsKitUnsupportedLanguageMessageUsesSupportedLanguages() {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let sessionState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: [],
            supportedLanguages: ["en", "ru"]
        )

        let state = TTSSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            sessionState: sessionState,
            languageCode: "ta"
        )

        XCTAssertEqual(
            state.ttsKitUnsupportedLanguageMessage,
            "TTSKit does not support Tamil 😔. Supported languages: English, Russian"
        )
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
        store.dependencies.capabilitySessions = .noop

        let failure = SessionFailure(
            reason: .networkLost,
            message: "Voice refresh failed.",
            occurredAt: Date()
        )
        let sessionState = SessionState(
            capability: .tts,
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
                    .init(instanceId: instanceId, message: failure.displayMessage)
                )
            )
        ) { state in
            state.error = failure.displayMessage
            state.isBusy = false
        }
    }

    func testSessionStateUpdatesVoicesEvenWhenUnchanged() async {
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

        var initialState = TTSSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.provider = provider
        initialState.voices = voices
        initialState.selectedVoiceID = "ava"
        initialState.isSelectionValid = true

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let sessionState = SessionState(
            capability: .tts,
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

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: true)
                )
            )
        )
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
                resourceID: "",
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
            state.selectedVoiceID = nil
            state.isSelectionValid = false
            state.isBusy = true
        }

        await store.receive(.validateSelection)

        let connectingState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connecting,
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
                resourceID: "",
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
            state.selectedVoiceID = nil
            state.isSelectionValid = false
            state.isBusy = true
        }

        await store.receive(.validateSelection)

        let connectedState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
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
            state.voices = voices
            state.isBusy = false
        }

        await store.receive(.validateSelection)
        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.tts])
    }

    func testTtsKitEntryEvaluatesProvisioningAndKeepsSelectionInvalidWithoutModel() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let voiceID = TtsKitVoiceCatalog.voices.first!.id
        let modelID = TTSModelVariant.defaultForCurrentPlatform.rawValue
        let entry = CapabilityStore.State.Entry(
            selection: RoleSelectionRecord(
                capability: .tts,
                instanceId: instanceId,
                resourceID: modelID,
                paramsJSON: TTSParams(voiceID: voiceID).toData() ?? Data(),
                updatedAt: Date()
            ),
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = StorageClient(
            selections: .init(
                apply: { _ in },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .noop,
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModelID = modelID
            state.selectedVoiceID = voiceID
            state.isBusy = true
        }

        await store.receive(.validateSelection)
        await store.receive(
            .response(.validationUpdated(.init(instanceId: instanceId, isValid: false)))
        )
        await store.receive(
            .response(
                .provisioningEvaluated(
                    .init(instanceId: instanceId, modelId: modelID, installedSize: 0, isComplete: false)
                )
            )
        ) { state in
            state.installedSize = 0
            state.isSelectionComplete = false
        }
        await store.receive(.validateSelection)
        await store.receive(
            .response(.validationUpdated(.init(instanceId: instanceId, isValid: false)))
        )

        XCTAssertFalse(store.state.isSelectionValid)
        XCTAssertFalse(store.state.isModelInstalled)
    }

    func testTtsKitVoiceChangeDoesNotResetProvisioningState() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let voices = Array(TtsKitVoiceCatalog.voices.prefix(2))
        let modelID = TTSModelVariant.defaultForCurrentPlatform.rawValue

        let updatedSelection = RoleSelectionRecord(
            capability: .tts,
            instanceId: instanceId,
            resourceID: modelID,
            paramsJSON: TTSParams(voiceID: voices[1].id).toData() ?? Data(),
            updatedAt: Date()
        )

        let store = TestStore(
            initialState: TTSSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                voices: voices,
                selectedModelID: modelID,
                selectedVoiceID: voices[0].id,
                installedSize: 1_024,
                isSelectionComplete: true,
                isSelectionValid: true
            )
        ) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = .testNoop

        let entry = CapabilityStore.State.Entry(
            selection: updatedSelection,
            provider: provider,
            providers: [provider]
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.voices = voices
            state.selectedModelID = modelID
            state.selectedVoiceID = voices[1].id
            state.installedSize = 1_024
            state.isSelectionComplete = true
            state.isSelectionValid = true
            state.error = nil
            state.isBusy = false
        }

        await store.receive(.validateSelection)
        await store.receive(
            .response(.validationUpdated(.init(instanceId: instanceId, isValid: true)))
        )
    }

    func testTtsKitDownloadPersistsInstallableAndValidatesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let voice = TtsKitVoiceCatalog.voices.first!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: tempDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let markerFile = tempDirectory.appendingPathComponent("marker.bin")
        try Data(repeating: 1, count: 1024).write(to: markerFile)
        let installEdits = InstallableEditRecorder()
        let provisioning = TestProvisioning(
            resultURL: tempDirectory,
            progress: [0.4, 1.0]
        )
        let capability = TestProvisioningTtsCapability(modelProvisioning: provisioning)
        let session = TtsSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        let sessionState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected
        )

        var capabilitySessions = CapabilitySessionsClient.noop
        capabilitySessions.withTtsSession = { body in
            try await body(session, sessionState)
        }

        let store = TestStore(
            initialState: TTSSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                voices: [voice],
                languageCode: "en",
                selectedModelID: TTSModelVariant.defaultForCurrentPlatform.rawValue,
                selectedVoiceID: voice.id,
                isSelectionValid: false
            )
        ) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = capabilitySessions
        store.dependencies.storageClient = StorageClient(
            selections: .init(
                apply: { _ in },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .init(
                edit: { edit in
                    await installEdits.record(edit)
                },
                delete: { _ in false },
                localURL: { _, _, _ in nil },
                snapshot: { _, _, _ in nil },
                markIncomplete: { _, _, _, _ in },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        await store.send(.downloadModel)
        await store.finish()

        let writes = await installEdits.snapshot()
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.capability, .tts)
        XCTAssertEqual(writes.first?.kind, .ttsKit)
        XCTAssertEqual(writes.first?.resourceID, TTSModelVariant.defaultForCurrentPlatform.rawValue)
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    func testTtsKitIgnoresProvisioningResponsesFromPreviousModel() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: "",
            authKind: .none
        )
        let oldModel = "0.6b"
        let newModel = "1.7b"

        let store = TestStore(
            initialState: TTSSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                selectedModelID: oldModel,
                selectedVoiceID: "serena",
                isDownloading: true,
                downloadFraction: 0.4,
                activeDownload: .init(instanceId: instanceId, modelId: oldModel)
            )
        ) {
            TTSSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.capabilitySessions = .noop
        store.dependencies.storageClient = StorageClient(
            selections: .init(
                apply: { _ in },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .init(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil },
                snapshot: { _, _, _ in nil },
                markIncomplete: { _, _, _, _ in },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        await store.send(.selectModel(newModel)) { state in
            state.selectedModelID = newModel
            state.installedSize = 0
            state.isSelectionComplete = false
            state.isDownloading = false
            state.downloadFraction = nil
            state.activeDownload = nil
            state.error = nil
        }

        await store.receive(.validateSelection)
        await store.receive(
            .response(
                .provisioningEvaluated(
                    .init(instanceId: instanceId, modelId: newModel, installedSize: 0, isComplete: false)
                )
            )
        ) {
            $0.installedSize = 0
            $0.isSelectionComplete = false
        }
        await store.receive(
            .response(.validationUpdated(.init(instanceId: instanceId, isValid: false)))
        )

        await store.send(
            .response(
                .downloadFinished(
                    .init(instanceId: instanceId, modelId: oldModel, installedSize: 123)
                )
            )
        )
        await store.send(
            .response(
                .provisioningEvaluated(
                    .init(instanceId: instanceId, modelId: oldModel, installedSize: 123, isComplete: true)
                )
            )
        )

        XCTAssertEqual(store.state.selectedModelID, newModel)
        XCTAssertEqual(store.state.installedSize, 0)
        XCTAssertFalse(store.state.isSelectionComplete)
        XCTAssertNil(store.state.activeDownload)
        XCTAssertFalse(store.state.isDownloading)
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

private actor InstallableEditRecorder {
    private var edits: [StorageInstallableEdit] = []

    func record(_ edit: StorageInstallableEdit) {
        edits.append(edit)
    }

    func snapshot() -> [StorageInstallableEdit] {
        edits
    }
}

private struct TestProvisioning: ModelProvisioning, Sendable {
    let resultURL: URL
    let progress: [Double]

    func downloadModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        handle()
    }

    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        handle()
    }

    func pullModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        handle()
    }

    private func handle() -> ModelProvisioningHandle {
        let stream = AsyncStream<ProvisionEvent> { continuation in
            continuation.yield(.started)
            for value in progress {
                continuation.yield(.progress(.init(fractionCompleted: value)))
            }
            continuation.yield(.completed(.init(location: resultURL)))
            continuation.finish()
        }
        return ModelProvisioningHandle(stream: stream, cancel: {})
    }
}

private final class TestProvisioningTtsCapability: TtsCapability {
    let modelProvisioning: ModelProvisioning?
    let supportsPause: Bool = false
    func supportedLanguages() async -> [String]? { nil }

    init(modelProvisioning: ModelProvisioning?) {
        self.modelProvisioning = modelProvisioning
    }

    func listModels(_ request: TtsModelListRequest) async throws {}
    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}
    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {}
    func events() -> AsyncStream<TtsSessionEvent> { AsyncStream { $0.finish() } }
}
