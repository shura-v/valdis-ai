@testable import Valdis
import ComposableArchitecture
import XCTest

final class CapabilitySetupFeatureTests: XCTestCase {
    @MainActor
    func testCapabilityEntryUpdateHydratesProvider() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost",
            authKind: .none
        )
        let selectionRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selectionRecord,
            provider: provider,
            providers: [provider]
        )
        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.ollama(
            .init(
                instanceId: provider.id,
                providerKind: provider.kind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef,
                hasStoredSecret: false,
                authKind: provider.authKind
            )
        )

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm
            )
        ) {
            CapabilitySetupFeature()
        }

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.capabilityEntry = entry
            state.pendingProviderId = nil
            state.selectedProviderId = provider.id
            state.lastHydration = hydrationPayload
        }

        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .ollama
            state.mode = .ollama(OllamaSetupFeature.State())
        }

        guard case let .ollama(initialPayload) = hydrationPayload else {
            return XCTFail("Expected ollama hydration payload")
        }

        await store.receive(.mode(.ollama(.loadInitial(initialPayload)))) { state in
            guard case var .ollama(childState) = state.mode else {
                return XCTFail("Expected ollama child state")
            }
            childState.instanceId = initialPayload.instanceId
            childState.providerKind = initialPayload.providerKind
            childState.baseURL = initialPayload.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL
            childState.keychainRef = initialPayload.keychainRef
            childState.hasStoredSecret = initialPayload.hasStoredSecret
            state.mode = .ollama(childState)
        }

        await store.finish()
    }

    @MainActor
    func testSelectProviderUpdatesSelectionAndInvokesStorage() async throws {
        let providerID = UUID()
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )

        var entry = CapabilityStore.State.Entry()
        entry.providers = [snapshot]

        let storage = StorageDependencySpy()

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                capabilityEntry: entry
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.storageClient = storage.client()

        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.ollama(
            .init(
                instanceId: providerID,
                providerKind: snapshot.kind,
                baseURL: snapshot.baseURL,
                keychainRef: snapshot.keychainRef,
                hasStoredSecret: false,
                authKind: snapshot.authKind
            )
        )

        await store.send(.selectProvider(providerID)) { state in
            state.pendingProviderId = providerID
            state.selectedProviderId = providerID
            state.lastHydration = hydrationPayload
        }
        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .ollama
            state.mode = .ollama(OllamaSetupFeature.State())
        }
        guard case let .ollama(initialPayload) = hydrationPayload else {
            return XCTFail("Expected ollama payload")
        }
        await store.receive(.mode(.ollama(.loadInitial(initialPayload)))) { state in
            guard case var .ollama(childState) = state.mode else {
                return XCTFail("Expected ollama child state")
            }
            childState.instanceId = initialPayload.instanceId
            childState.providerKind = initialPayload.providerKind
            childState.baseURL = initialPayload.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL
            childState.keychainRef = initialPayload.keychainRef
            childState.hasStoredSecret = initialPayload.hasStoredSecret
            state.mode = .ollama(childState)
        }

        await store.send(.selectProvider(providerID))

        await store.finish()

        let applyCalls = await storage.selectionWrites()
        XCTAssertEqual(applyCalls.count, 2)
        XCTAssertEqual(applyCalls.first?.instanceId, providerID)
        XCTAssertEqual(applyCalls.first?.capability, .llm)
        XCTAssertEqual(applyCalls.last?.instanceId, providerID)
        XCTAssertEqual(applyCalls.last?.capability, .llm)
    }

    @MainActor
    func testSelectProviderIgnoresMissingSnapshot() async throws {
        let providerID = UUID()
        let storage = StorageDependencySpy()

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm
            )
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.storageClient = storage.client()

        await store.send(.selectProvider(providerID))
        await store.finish()

        let writes = await storage.selectionWrites()
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(store.state.pendingProviderId)
        XCTAssertNil(store.state.selectedProviderId)
    }

    func testIsProviderConfiguredRequiresSelectionAndConnectedSession() {
        let instanceId = UUID()
        var state = CapabilitySetupFeature.State(
            capability: .llm,
            providerKind: .ollama
        )
        state.capabilityEntry.selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: .now
        )

        var child = OllamaSetupFeature.State()
        child.instanceId = instanceId
        child.providerKind = .ollama
        child.baseURL = "http://localhost:11434"
        state.mode = .ollama(child)

        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .bearer
        )

        var sessionState = SessionState(
            capability: .llm,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )

        XCTAssertTrue(state.isProviderConfigured(sessionState: sessionState))

        sessionState.phase = .connecting
        XCTAssertFalse(state.isProviderConfigured(sessionState: sessionState))
    }

    func testIsProviderConfiguredFallsBackForSTT() {
        var state = CapabilitySetupFeature.State(
            capability: .stt
        )
        var child = WhisperProviderSetupFeature.State()
        child.isValid = true
        state.mode = .whisper(child)

        XCTAssertTrue(state.isProviderConfigured(sessionState: nil))

        child.isValid = false
        state.mode = .whisper(child)

        XCTAssertFalse(state.isProviderConfigured(sessionState: nil))
    }

    @MainActor
    func testTtsKitProviderHydratesDedicatedSetupMode() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let selectionRecord = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selectionRecord,
            provider: provider,
            providers: [provider]
        )
        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.ttsKit(provider.id)

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .tts
            )
        ) {
            CapabilitySetupFeature()
        }

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.capabilityEntry = entry
            state.pendingProviderId = nil
            state.selectedProviderId = provider.id
            state.lastHydration = hydrationPayload
        }

        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .ttsKit
            state.mode = .ttsKit(TtsKitProviderSetupFeature.State())
        }

        await store.receive(.mode(.ttsKit(.loadInitial(provider.id)))) { state in
            guard case var .ttsKit(childState) = state.mode else {
                return XCTFail("Expected TTSKit child state")
            }
            childState.instanceId = provider.id
            childState.isValid = true
            state.mode = .ttsKit(childState)
        }

        await store.finish()
    }

    func testIsProviderConfiguredReturnsTrueForTtsKitWhenProviderExists() {
        var state = CapabilitySetupFeature.State(
            capability: .tts
        )
        var child = TtsKitProviderSetupFeature.State()
        child.instanceId = UUID()
        child.isValid = true
        state.mode = .ttsKit(child)

        XCTAssertTrue(state.isProviderConfigured(sessionState: nil))
    }

    @MainActor
    func testLanguagesResponsePersistsDefaultWhenMissingSelection() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                capabilityEntry: entry,
                selectedProviderId: provider.id
            )
        ) {
            CapabilitySetupFeature()
        }

        store.exhaustivity = .off

        let languageUpdates = LockIsolated<[String]>([])
        store.dependencies.appSettingsClient.setLanguageCode = { code in
            languageUpdates.withValue { $0.append(code) }
        }

        await store.send(.languagesResponse(.loaded(["zz"]))) { state in
            state.availableLanguages = ["zz"]
            state.selectedLanguageCode = "zz"
        }

        await store.finish()
        XCTAssertTrue(languageUpdates.value.isEmpty)
    }

    @MainActor
    func testSelectLanguagePersistsWithSelectedProvider() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(
            initialState: CapabilitySetupFeature.State(
                capability: .llm,
                capabilityEntry: entry,
                selectedProviderId: provider.id
            )
        ) {
            CapabilitySetupFeature()
        }

        store.exhaustivity = .off

        let languageUpdates = LockIsolated<[String]>([])
        store.dependencies.appSettingsClient.setLanguageCode = { code in
            languageUpdates.withValue { $0.append(code) }
        }

        await store.send(.selectLanguage("es")) { state in
            state.selectedLanguageCode = "es"
        }

        await store.finish()
        XCTAssertEqual(languageUpdates.value, ["es"])
    }

    @MainActor
    func testLoadLanguagesCollapsesChineseVariantsIntoGenericChinese() async throws {
        let store = TestStore(
            initialState: CapabilitySetupFeature.State(capability: .llm)
        ) {
            CapabilitySetupFeature()
        }

        store.dependencies.appleTTSVoices = .init(
            invalidateVoiceCache: {},
            loadVoices: { _ in
                [
                    TTSVoice(id: "cn", name: "Tingting", language: "zh-CN"),
                    TTSVoice(id: "tw", name: "Mei-Jia", language: "zh-TW"),
                    TTSVoice(id: "en", name: "Samantha", language: "en-US")
                ]
            }
        )

        await store.send(.loadLanguages) {
            $0.isLoadingLanguages = true
        }

        await store.receive(.languagesResponse(.loaded(["en", "zh"]))) {
            $0.isLoadingLanguages = false
            $0.availableLanguages = ["en", "zh"]
            $0.selectedLanguageCode = "en"
        }
    }

}

private final class StorageDependencySpy: @unchecked Sendable {
    private actor State {
        var writes: [StorageSelectionWrite] = []

        func record(_ write: StorageSelectionWrite) {
            writes.append(write)
        }

        func snapshot() -> [StorageSelectionWrite] {
            writes
        }
    }

    private let state = State()

    func client() -> StorageClient {
        StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await self.state.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .noop,
            installables: .unimplemented,
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )
    }

    func selectionWrites() async -> [StorageSelectionWrite] {
        await state.snapshot()
    }
}
