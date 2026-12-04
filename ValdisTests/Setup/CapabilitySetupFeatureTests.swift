@testable import Valdis
import ComposableArchitecture
import XCTest

final class CapabilitySetupFeatureTests: XCTestCase {
    @MainActor
    func testDeletingSelectedHttpConnectionRequiresChoosingAnotherProvider() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "http://localhost",
            authKind: .none
        )
        let selectionRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "work-model",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let other = ProviderSnapshot(id: UUID(), capability: .llm, kind: .apple, label: "Apple", baseURL: "")
        let entry = CapabilityStore.State.Entry(selection: selectionRecord, provider: provider, providers: [provider, other])
        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.http(provider.id)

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
            state.providerKind = .http
            state.mode = .http(provider.id)
        }

        let remaining = CapabilityStore.State.Entry(providers: [other])
        await store.send(.capabilityEntryUpdated(remaining)) {
            $0.capabilityEntry = remaining
            $0.selectedProviderId = nil
            $0.lastHydration = .some(.none)
        }
        await store.receive(.hydrate(.none)) {
            $0.providerKind = nil
            $0.mode = .idle
        }

        await store.finish()
    }

    @MainActor
    func testSelectProviderUpdatesSelectionAndInvokesStorage() async throws {
        let providerID = UUID()
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .http,
            label: "Work",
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
        store.dependencies.storageClient.providerInstances.snapshot = { $0 == providerID ? snapshot : nil }

        let hydrationPayload = CapabilitySetupFeature.ProviderHydration.http(providerID)

        await store.send(.selectProvider(providerID)) { state in
            state.pendingProviderId = providerID
            state.selectedProviderId = providerID
            state.lastHydration = hydrationPayload
        }
        await store.receive(.hydrate(hydrationPayload)) { state in
            state.providerKind = .http
            state.mode = .http(providerID)
        }

        await store.finish()

        let applyCalls = await storage.selectionWrites()
        XCTAssertEqual(applyCalls.count, 1)
        XCTAssertEqual(applyCalls.first?.resourceID, "")
        XCTAssertEqual(applyCalls.first?.instanceId, providerID)
        XCTAssertEqual(applyCalls.first?.capability, .llm)
    }

    @MainActor
    func testLateRememberedResourceCannotOverwriteNewerPick() async {
        let a = httpProvider("A"), b = httpProvider("B")
        let store = pickerStore([a, b])
        let readingA = PausedStorageCall(started: expectation(description: "A started reading its remembered model"))
        let writes = LockIsolated<[StorageSelectionWrite]>([])
        store.dependencies.storageClient.lastResource.snapshot = { id in
            if id == a.id { await readingA.pause() }
            return .init(instanceId: id, resourceID: id == a.id ? "model-a" : "model-b", paramsJSON: Data(), updatedAt: .now)
        }
        store.dependencies.storageClient.selections.apply = { write in writes.withValue { $0.append(write) } }

        await store.send(.selectProvider(a.id))
        await fulfillment(of: [readingA.started], timeout: 2)
        await store.send(.selectProvider(b.id)).finish()
        readingA.resume()
        await store.finish()

        XCTAssertEqual(writes.value.map(\.instanceId), [b.id])
        XCTAssertEqual(writes.value.map(\.resourceID), ["model-b"])
        XCTAssertEqual(store.state.selectedProviderId, b.id)
    }

    @MainActor
    func testNewPickPersistsAfterAlreadyStartedWrite() async {
        let a = httpProvider("A"), b = httpProvider("B")
        let store = pickerStore([a, b])
        let writingA = PausedStorageCall(started: expectation(description: "A entered storage.apply"))
        let readingB = expectation(description: "B started restoring its model")
        let writes = LockIsolated<[UUID]>([])
        store.dependencies.storageClient.lastResource.snapshot = { id in
            if id == b.id { readingB.fulfill() }
            return nil
        }
        store.dependencies.storageClient.selections.apply = { write in
            if write.instanceId == a.id { await writingA.pause() }
            writes.withValue { $0.append(write.instanceId) }
        }

        await store.send(.selectProvider(a.id))
        await fulfillment(of: [writingA.started], timeout: 2)
        await store.send(.selectProvider(b.id))
        await fulfillment(of: [readingB], timeout: 2)
        writingA.resume()
        await store.finish()

        XCTAssertEqual(writes.value, [a.id, b.id])
        XCTAssertEqual(store.state.selectedProviderId, b.id)
    }

    @MainActor
    func testConfirmedDeleteOutlastsStartedWriteAndStalePicker() async {
        let a = httpProvider("A")
        let row = HttpConnectionsFeature.Connection(id: a.id, alias: a.label, apiType: .completions, baseURL: a.baseURL, hasAPIKey: false)
        let store = pickerStore([a], connections: [row])
        let writing = PausedStorageCall(started: expectation(description: "Selection write started"))
        let exists = LockIsolated(true)
        let persisted = LockIsolated<UUID?>(nil)
        store.dependencies.storageClient.providerInstances.snapshot = { _ in exists.value ? a : nil }
        store.dependencies.storageClient.selections.apply = { write in
            if exists.value { await writing.pause() }
            persisted.setValue(write.instanceId)
        }
        store.dependencies.storageClient.httpConnections = .init(list: { [] }, save: { _ in XCTFail("Unexpected save") }, delete: { id in
            XCTAssertEqual(id, a.id)
            exists.setValue(false)
            persisted.setValue(nil)
        })

        await store.send(.selectProvider(a.id))
        await fulfillment(of: [writing.started], timeout: 2)
        await store.send(.httpConnections(.deleteTapped(a.id)))
        await store.send(.httpConnections(.deleteAlert(.presented(.confirm(a.id)))))
        writing.resume()
        await store.receive(\.httpConnections.loaded)
        // The provider-list observation has not delivered the deletion to the picker yet.
        await store.send(.selectProvider(a.id)).finish()
        await store.send(.capabilityEntryUpdated(.init()))
        await store.finish()

        XCTAssertNil(persisted.value)
        XCTAssertNil(store.state.selectedProviderId)
    }

    private func httpProvider(_ label: String) -> ProviderSnapshot {
        .init(id: UUID(), capability: .llm, kind: .http, label: label, baseURL: "https://fixture.test/v1")
    }

    @MainActor
    private func pickerStore(_ providers: [ProviderSnapshot], connections: [HttpConnectionsFeature.Connection] = []) -> TestStoreOf<CapabilitySetupFeature> {
        let store = TestStore(initialState: CapabilitySetupFeature.State(capability: .llm,
            httpConnections: .init(connections: connections), capabilityEntry: .init(providers: providers))) {
            CapabilitySetupFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.storageClient.providerInstances.snapshot = { id in providers.first { $0.id == id } }
        return store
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
            providerKind: .http
        )
        state.capabilityEntry.selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: .now
        )

        state.mode = .http(instanceId)

        let snapshot = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .bearer
        )

        state.capabilityEntry.provider = snapshot
        var sessionState = SessionState(
            capability: .llm,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )

        XCTAssertTrue(state.isProviderConfigured(sessionState: sessionState))

        sessionState.phase = .connecting
        XCTAssertFalse(state.isProviderConfigured(sessionState: sessionState))

        sessionState.phase = .failed
        XCTAssertTrue(state.isProviderConfigured(sessionState: sessionState))

        sessionState.phase = .connected
        state.capabilityEntry.provider?.apiType = .responses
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
            kind: .http,
            label: "Work",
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
            kind: .http,
            label: "Work",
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

    @MainActor
    func testServerBackedEntryUpdateForSameInstancePreservesUnsavedDraft() async {
        let providerID = UUID()
        let initialSnapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .serverBacked,
            label: "Valdis on your Mac",
            baseURL: "",
            authKind: .none
        )
        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: providerID,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let initialEntry = CapabilityStore.State.Entry(
            selection: selection,
            provider: initialSnapshot,
            providers: [initialSnapshot]
        )
        let initialPayload = ServerBackedSetupFeature.InitialPayload(
            instanceId: providerID,
            baseURL: "",
            isPersisted: false,
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none
        )

        let store = TestStore(initialState: CapabilitySetupFeature.State(capability: .llm)) {
            CapabilitySetupFeature()
        }
        store.dependencies.storageClient = .unimplemented

        await store.send(.capabilityEntryUpdated(initialEntry)) {
            $0.capabilityEntry = initialEntry
            $0.selectedProviderId = providerID
            $0.lastHydration = .serverBacked(initialPayload)
        }
        await store.receive(.hydrate(.serverBacked(initialPayload))) {
            $0.providerKind = .serverBacked
            $0.mode = .serverBacked(ServerBackedSetupFeature.State())
        }
        await store.receive(.mode(.serverBacked(.loadInitial(initialPayload)))) {
            var expected = ServerBackedSetupFeature.State()
            expected.instanceId = providerID
            $0.mode = .serverBacked(expected)
        }

        await store.send(.mode(.serverBacked(.setHost("https://my-mac.ts.net")))) {
            var expected = ServerBackedSetupFeature.State()
            expected.instanceId = providerID
            expected.host = "https://my-mac.ts.net"
            $0.mode = .serverBacked(expected)
        }

        let updatedSnapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: .serverBacked,
            label: "Valdis on your Mac",
            baseURL: "wss://previous.ts.net:11303",
            authKind: .none
        )
        let updatedEntry = CapabilityStore.State.Entry(
            selection: selection,
            provider: updatedSnapshot,
            providers: [updatedSnapshot]
        )
        let updatedPayload = ServerBackedSetupFeature.InitialPayload(
            instanceId: providerID,
            baseURL: "wss://previous.ts.net:11303",
            isPersisted: true,
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none
        )

        await store.send(.capabilityEntryUpdated(updatedEntry)) {
            $0.capabilityEntry = updatedEntry
            $0.lastHydration = .serverBacked(updatedPayload)
        }
        await store.receive(.hydrate(.serverBacked(updatedPayload)))
        await store.finish()
    }

}

// Models a storage call that has started and finishes even if its task is cancelled.
private struct PausedStorageCall: Sendable {
    let started: XCTestExpectation
    private let continuation = LockIsolated<CheckedContinuation<Void, Never>?>(nil)

    init(started: XCTestExpectation) { self.started = started }

    func pause() async {
        await withCheckedContinuation {
            continuation.setValue($0)
            started.fulfill()
        }
    }

    func resume() { continuation.value?.resume() }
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
