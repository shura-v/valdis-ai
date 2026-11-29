import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
    func testSelectionRecordCreatesSessionsOncePerCapability() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sttRecorder = InvocationRecorder<ProviderSnapshot>()
        let ttsRecorder = InvocationRecorder<ProviderSnapshot>()

        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let sttSupport = STTModelSupport(defaultModel: "base", supportedModels: ["base", "large"])
        let ttsVoices = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "liam", name: "Liam", language: "en-GB")
        ]

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: SttCapabilityFactory { snapshot in
                await sttRecorder.record(snapshot)
                return InventoryReportingSttCapability(support: sttSupport)
            },
            ttsFactory: TtsCapabilityFactory { snapshot in
                await ttsRecorder.record(snapshot)
                return InventoryReportingTtsCapability(voices: ttsVoices)
            },
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let llmSelection = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")
        let sttSelection = makeSnapshot(capability: .stt, kind: .whisper)
        let ttsSelection = makeSnapshot(capability: .tts, kind: .apple)

        try await applySelection(llmSelection, capability: .llm, registry: registry, store: providerStore)
        try await applySelection(
            sttSelection,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "base"
        )
        try await applySelection(ttsSelection, capability: .tts, registry: registry, store: providerStore)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await applySelection(llmSelection, capability: .llm, registry: registry, store: providerStore)
        try await applySelection(
            sttSelection,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "base"
        )
        try await applySelection(ttsSelection, capability: .tts, registry: registry, store: providerStore)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)
    }

    func testClearingSelectionResetsCapability() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        try await registry.withLlmSession { _, _ in }

        try await applySelection(nil, capability: .llm, registry: registry, store: providerStore)

        do {
            try await registry.withLlmSession { _, _ in }
            XCTFail("Expected withLlmSession to throw when selection is cleared")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.unavailable))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChangingDescriptorRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let firstSnapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")
        let secondSnapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://backup.invalid/v1")

        try await applySelection(firstSnapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        try await applySelection(secondSnapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, firstSnapshot)
        XCTAssertEqual(values.last, secondSnapshot)
    }

    func testStorageSnapshotEditsReconnectSession() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()

        let initialURL = "http://primary.local"
        let updatedURL = "http://updated.local"

        try await storage.httpConnections.save(.init(
            id: nil, alias: "Primary", apiType: .completions, baseURL: initialURL, credential: .unchanged
        ))
        let connections = try await storage.httpConnections.list()
        let instanceId = try XCTUnwrap(connections.first?.id)
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: storageClient.providerInstances,
            storageSelections: storageClient.selections
        )
        await registry.bootstrapObservers()
        await registry._testAwaitBootstrap()

        let initialSnapshot = makeSnapshot(
            capability: .llm,
            kind: .http,
            baseURL: initialURL,
            id: instanceId
        )
        try await registry.applySelectionRecord(
            makeSelectionRecord(for: initialSnapshot, capability: .llm),
            capability: .llm
        )

        let initialConnected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected &&
                state.provider?.id == instanceId &&
                state.provider?.baseURL == initialURL
        }
        XCTAssertTrue(initialConnected, "Expected manual selection to build initial session")

        try await storage.httpConnections.save(.init(
            id: instanceId, alias: "Primary", apiType: .responses, baseURL: updatedURL, credential: .unchanged
        ))

        let reconnected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected &&
                state.provider?.id == instanceId && state.provider?.apiType == .responses &&
                state.provider?.baseURL == updatedURL
        }
        XCTAssertTrue(reconnected, "Expected provider snapshot edits to trigger reconnect with updated snapshot")
        _ = registry
    }

    func testRepeatedSelectionRecordDoesNotRestartSession() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .http,
            baseURL: "http://primary.local"
        )
        let providerInstances = StorageProviderInstancesClient(
            list: { _ in [] },
            edit: { _ in nil },
            snapshot: { id in
                guard id == snapshot.id else { return nil }
                return snapshot
            },
            kind: { id in
                guard id == snapshot.id else { return nil }
                return snapshot.kind
            },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { providerSnapshot in
                await recorder.record(providerSnapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: providerInstances,
            storageSelections: .noop,
        )

        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: snapshot.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )

        try await registry.applySelectionRecord(record, capability: .llm)
        await assertRecorderCount(recorder, equals: 1)
        try await registry.applySelectionRecord(record, capability: .llm)
        await assertRecorderCount(recorder, equals: 1)
    }
}
