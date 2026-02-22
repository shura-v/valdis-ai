import XCTest
@testable import Valdis

final class CapabilitySessionRegistryTests: XCTestCase {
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
                return (TestLlmCapability(), nil)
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

        let llmSelection = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        let sttSelection = makeSnapshot(capability: .stt, kind: .whisper)
        let ttsSelection = makeSnapshot(capability: .tts, kind: .apple)

        try await applySelection(llmSelection, capability: .llm, registry: registry, store: providerStore)
        try await applySelection(sttSelection, capability: .stt, registry: registry, store: providerStore)
        try await applySelection(ttsSelection, capability: .tts, registry: registry, store: providerStore)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await applySelection(llmSelection, capability: .llm, registry: registry, store: providerStore)
        try await applySelection(sttSelection, capability: .stt, registry: registry, store: providerStore)
        try await applySelection(ttsSelection, capability: .tts, registry: registry, store: providerStore)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)
    }

    func testOllamaSkippedWhenBaseURLMissing() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: ""
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.provider?.id, llmSelection.id)
        XCTAssertNil(state.failure)
        let invocations = await llmRecorder.recordedValues
        XCTAssertTrue(invocations.isEmpty)
    }

    func testOpenAICompatibleSkippedWhenMissingCredentials() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = makeSnapshot(
            capability: .llm,
            kind: .openAICompatible,
            baseURL: ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL,
            authKind: .bearer,
            keychainRef: "",
            credentials: nil
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.provider?.id, llmSelection.id)
        XCTAssertNil(state.failure)
        let invocations = await llmRecorder.recordedValues
        XCTAssertTrue(invocations.isEmpty)
    }

    func testLMStudioDoesNotSkipWhenCredentialsMissing() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .openAICompatible,
            label: "LM Studio",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL,
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(timeIntervalSince1970: 0),
            params: ProviderInstanceParams(openAICompatibleKind: "lmstudio")
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)
        await assertRecorderCount(llmRecorder, equals: 1)
    }

    func testAnthropicSkippedWhenMissingCredentials() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = makeSnapshot(
            capability: .llm,
            kind: .anthropic,
            baseURL: ProviderDefaults.LLM.Anthropic.baseURL,
            authKind: .bearer,
            keychainRef: "",
            credentials: nil
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.provider?.id, llmSelection.id)
        XCTAssertNil(state.failure)
        let invocations = await llmRecorder.recordedValues
        XCTAssertTrue(invocations.isEmpty)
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
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        try await registry.withLlmSession { _, _ in }

        try await applySelection(nil, capability: .llm, registry: registry, store: providerStore)

        do {
            try await registry.withLlmSession { _, _ in }
            XCTFail("Expected withLlmSession to throw when selection is cleared")
        } catch let error as CapabilitySessionRegistryError {
            XCTAssertEqual(error, .capabilityNotConfigured(.llm))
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
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let firstSnapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        let secondSnapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.backup")

        try await applySelection(firstSnapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        try await applySelection(secondSnapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, firstSnapshot)
        XCTAssertEqual(values.last, secondSnapshot)
    }

    func testModelUnloadRunsWhenSelectionChangesModel() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let recordingCapability = RecordingUnloadLlmCapability()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in
                (recordingCapability, nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let provider = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        await providerStore.upsert(provider)

        let initialRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "model-a",
            paramsJSON: Data(),
            updatedAt: .now
        )

        try await registry.applySelectionRecord(initialRecord, capability: .llm)
        try await registry.withLlmSession { _, _ in }

        let eventStream = await registry.events()
        let lifecycleEventsTask = Task<[ModelLifecycleEvent], Never> {
            var iterator = eventStream.makeAsyncIterator()
            var collected: [ModelLifecycleEvent] = []
            while let event = await iterator.next() {
                if case let .modelLifecycle(payload) = event {
                    collected.append(payload)
                    if payload.status == .succeeded {
                        break
                    }
                }
            }
            return collected
        }

        let updatedRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: provider.id,
            resourceID: "model-b",
            paramsJSON: Data(),
            updatedAt: .now
        )

        try await registry.applySelectionRecord(updatedRecord, capability: .llm)

        let didUnload = await recordingCapability.waitForUnloadCount(1)
        XCTAssertTrue(didUnload)
        let unloaded = await recordingCapability.recordedUnloads()
        XCTAssertEqual(unloaded, ["model-a"])

        let lifecycleEvents = await lifecycleEventsTask.value
        XCTAssertEqual(lifecycleEvents.map(\.status), [.started, .succeeded])
        XCTAssertTrue(lifecycleEvents.allSatisfy { $0.modelID == "model-a" })
    }

    func testStorageSnapshotEditsReconnectSession() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()

        let initialURL = "http://primary.local"
        let updatedURL = "http://updated.local"

        let instanceId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .ollama,
            label: "Primary",
            baseURL: initialURL
        )
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                return (TestLlmCapability(), nil)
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
            kind: .ollama,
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

        _ = await storage.providerInstances.edit(
            id: instanceId,
            baseURL: updatedURL
        )

        let reconnected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected &&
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
            kind: .ollama,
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
                return (TestLlmCapability(), nil)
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

    func testRefreshInventoryWhileConnectedRunsHandshake() async throws {
        let capability = CountingLlmCapability()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                _ = snapshot
                return (capability, nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://ollama.local"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let connected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected
        }
        XCTAssertTrue(connected)

        let initialCount = await capability.count()
        await registry.refreshInventory(capability: .llm)

        let deadline = Date().addingTimeInterval(1)
        var didRefresh = false
        while Date() < deadline {
            let current = await capability.count()
            if current >= initialCount + 1 {
                didRefresh = true
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertTrue(didRefresh, "Expected refreshInventory to re-run LLM handshake when connected")
    }

    func testModelSelectionChangeRefreshesLlmInventoryWithoutReconnect() async throws {
        let capability = CountingLlmCapability()
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (capability, nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://ollama.local"
        )
        await providerStore.upsert(snapshot)

        let initialRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: snapshot.id,
            resourceID: "model-a",
            paramsJSON: Data(),
            updatedAt: .now
        )
        try await registry.applySelectionRecord(initialRecord, capability: .llm)
        let connected = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected
        }
        XCTAssertTrue(connected)
        await assertRecorderCount(recorder, equals: 1)

        let initialListModelsCount = await capability.count()

        let updatedRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: snapshot.id,
            resourceID: "model-b",
            paramsJSON: Data(),
            updatedAt: .now
        )
        try await registry.applySelectionRecord(updatedRecord, capability: .llm)

        let refreshed = await waitUntil(timeout: 1) {
            await capability.count() >= initialListModelsCount + 1
        }
        XCTAssertTrue(refreshed, "Expected model selection apply to trigger connected LLM inventory refresh")
        await assertRecorderCount(recorder, equals: 1)
    }

    func testRefreshInventoryWhileFailedForcesReconnect() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://ollama.local"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        await registry.teardownLlmConnection(reason: .explicitReset)
        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .failed
        }

        await registry.refreshInventory(capability: .llm)

        await assertRecorderCount(recorder, equals: 2)
    }

    func testRefreshInventoryWhileConnectingIsNoop() async throws {
        let recorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await recorder.record(snapshot)
                return (TestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://ollama.local"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        await assertRecorderCount(recorder, equals: 1)

        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connecting
        }

        await registry.refreshInventory(capability: .llm)

        await assertRecorderCount(recorder, equals: 1)
    }

    func testPeriodicProbeRunsForConnectedSession() async throws {
        let capability = CountingLlmCapability()
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        try await registry.withLlmSession { _, _ in }

        let didProbe = await waitUntil(timeout: 2) {
            await capability.count() >= 2
        }

        XCTAssertTrue(didProbe)
    }

    func testPeriodicProbeFailureForcesReconnect() async throws {
        let capability = CountingLlmCapability(failureIndices: [2])
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        try await registry.withLlmSession { _, _ in }

        let reconnected = await waitUntil(timeout: 3) {
            let count = await capability.count()
            let state = await sessionRegistry.currentState(for: .llm)
            return count >= 3 && state.phase == .connected
        }

        XCTAssertTrue(reconnected, "Expected periodic probe failure to trigger reconnect and return to connected phase")
    }

    func testHandshakeFailureForLocalProviderRecovers() async throws {
        let capability = CountingLlmCapability(failureIndices: [1])
        let policy = SessionPolicy(periodicProbeInterval: .milliseconds(50))
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let recovered = await waitUntil(timeout: 3) {
            let state = await sessionRegistry.currentState(for: .llm)
            return state.phase == .connected
        }

        XCTAssertTrue(recovered, "Expected handshake failures for local providers to recover automatically")
    }

    func testHandshakeWarningSetsFailureWhileConnected() async throws {
        let capability = WarningLlmCapability(models: ["gpt"], warning: "upstream provider offline")
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://example.local"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected)
        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.failure?.message, "upstream provider offline")
    }

    func testAppleHandshakeSuccessPopulatesInventory() async throws {
        let capability = StaticModelsLlmCapability(
            models: [ProviderDefaults.LLM.Apple.defaultModelID]
        )
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .apple
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected)

        let state = await sessionRegistry.currentState(for: .llm)
        let item = try XCTUnwrap(state.inventory.first)
        XCTAssertEqual(item.id, ProviderDefaults.LLM.Apple.defaultModelID)
        XCTAssertEqual(item.displayName, ProviderDefaults.LLM.Apple.defaultModelDisplayName)
    }

    func testAppleHandshakeFailureSetsSessionFailed() async throws {
        let error = ProviderError.capabilityUnavailable(
            ProviderDefaults.LLM.Apple.unavailableErrorMessage
        )
        let capability = FailingLlmCapability(error: error)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .apple
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let failed = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .failed }
        XCTAssertTrue(failed)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.failure?.displayMessage, error.localizedDescription)
    }

    func testTransportEventsUpdateSessionState() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .ollama,
                baseURL: "http://example.local"
            )
            state.phase = .connecting
            state.failure = nil
        }

        await registry.handleTransportEvent(
            capability: .llm,
            event: .connected
        )

        var current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertNil(current.failure)

        await registry.handleTransportEvent(
            capability: .llm,
            event: .disconnected(RealtimeSessionDisconnection(reason: "network jitter", willRetry: true))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.displayMessage, "network jitter")

        await registry.handleTransportEvent(
            capability: .llm,
            event: .disconnected(RealtimeSessionDisconnection(reason: "fatal drop", willRetry: false))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "fatal drop")

        await registry.handleTransportEvent(
            capability: .llm,
            event: .failure(RealtimeSessionFailure(error: RealtimeErrorPayload(message: "codec failure")))
        )

        current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .failed)
        XCTAssertEqual(current.failure?.displayMessage, "codec failure")
    }

    func testRedundantConnectedEventKeepsStateConnected() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )

        await registry.updateState(for: .llm) { state in
            state.provider = makeSnapshot(
                capability: .llm,
                kind: .serverBacked,
                baseURL: "wss://example.com"
            )
            state.phase = .connected
            state.failure = SessionFailure(
                reason: .networkLost,
                message: "previous drop",
                occurredAt: .now
            )
        }

        await registry.handleTransportEvent(
            capability: .llm,
            event: .connected
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connected)
        XCTAssertNil(current.failure)
    }

    func testTransportMessageDoesNotEmitSessionStateWhileConnectedClearsFailure() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: "previous failure",
                occurredAt: .now
            )
        }

        let stream = await sessionRegistry.observe(capability: .llm, replayCurrent: false)
        let probe = SessionStateStreamProbe()
        let streamTask = Task {
            var iterator = stream.makeAsyncIterator()
            while let state = await iterator.next() {
                await probe.append(state)
            }
        }
        defer { streamTask.cancel() }

        let envelope = RealtimeEventEnvelope(type: .historySyncResponse, payloadData: Data())
        await registry.handleTransportEvent(
            capability: .llm,
            event: .message(envelope)
        )

        await Task.yield()
        let messageEmissions = await probe.count()
        XCTAssertEqual(messageEmissions, 0)

        let stateAfterMessage = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(stateAfterMessage.phase, .failed)
        XCTAssertEqual(stateAfterMessage.failure?.displayMessage, "previous failure")

        await registry.handleTransportEvent(
            capability: .llm,
            event: .connected
        )

        let connectedState = await waitForValue(
            timeout: 1,
            pollInterval: 10_000_000
        ) {
            await probe.last()
        }

        XCTAssertNotNil(connectedState, "Expected connected event to emit a new session state")
        XCTAssertEqual(connectedState?.phase, .connecting)
        XCTAssertNil(connectedState?.failure)
    }

    func testLlmHandshakePopulatesInventory() async throws {
        let models = [
            LlmModel(id: "llama3", supportedInputs: .init(text: .supported, image: .supported)),
            LlmModel(id: "phi3", supportedInputs: .init(text: .supported, image: .unknown))
        ]
        let capability = InventoryReportingLlmCapability(models: models)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in (capability, nil) },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let expectedInventory = [
            CapabilityInventoryItem.llmModel(
                id: "llama3",
                metadata: .init(supportedInputs: .init(text: .supported, image: .supported))
            ),
            CapabilityInventoryItem.llmModel(
                id: "phi3",
                metadata: .init(supportedInputs: .init(text: .supported, image: .unknown))
            )
        ]
        let populated = await awaitState(sessionRegistry, capability: .llm) { state in
            state.phase == .connected && state.inventory == expectedInventory
        }
        XCTAssertTrue(populated, "Expected handshake to populate inventory before connected phase completes")

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.inventory, expectedInventory)
    }

    func testServerBackedHandshakeFailureTearsDownConnection() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let policy = SessionPolicy(reconnectDelay: .zero)
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .noop,
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let session = LlmSession(
            snapshot: snapshot,
            capability: TestLlmCapability(),
            policy: policy
        )

        await registry._testInjectLlmConnection(
            snapshot: snapshot,
            session: session
        )

        let didHandleFailure = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await registry.handleLlmHandshakeFailure(
                    session: session,
                    snapshot: snapshot,
                    error: TransportError.localFailure("WebSocket connection is not established")
                )
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        XCTAssertTrue(didHandleFailure, "Handshake failure handling timed out")

        let hasConnection = await registry._testHasActiveConnection(.llm)
        XCTAssertFalse(
            hasConnection,
            "Expected server-backed handshake failure to tear down the active connection"
        )

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .disconnecting)
        XCTAssertEqual(state.failure?.reason, .networkLost)
    }

    func testSttHandshakePopulatesInventory() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "large"])
        let capability = InventoryReportingSttCapability(support: support)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { _ in capability },
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .stt,
            kind: .whisper,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .stt, registry: registry, store: providerStore)

        let expectedInventory = support.supportedModels.map {
            CapabilityInventoryItem.sttModel(id: $0, isDefault: $0 == support.defaultModel)
        }
        let populated = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .connected && state.inventory == expectedInventory
        }
        XCTAssertTrue(populated, "Expected STT handshake to populate inventory before connected phase completes")

        let current = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(current.inventory, expectedInventory)
    }

    func testWithSttSessionPauseResumeKeepsConnectionAlive() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base"])
        let capability = PauseResumeTrackingSttCapability(support: support)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let sttRecorder = InvocationRecorder<ProviderSnapshot>()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { snapshot in
                await sttRecorder.record(snapshot)
                return capability
            },
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let snapshot = makeSnapshot(
            capability: .stt,
            kind: .whisper,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .stt, registry: registry, store: providerStore)

        let connected = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .connected
        }
        XCTAssertTrue(connected)

        let transcriptionID = UUID()
        let sessionIdentifier = try await registry.withSttSession { session, _ in
            try await session.startTranscribe(
                SttTranscriptionRequest(
                    transcriptionID: transcriptionID,
                    modelID: "preferred",
                    params: STTParams()
                )
            )
            try await session.pauseTranscribe(transcriptionID: transcriptionID)
            try await session.resumeTranscribe(transcriptionID: transcriptionID)
            return ObjectIdentifier(session)
        }

        let secondIdentifier = try await registry.withSttSession { session, _ in
            ObjectIdentifier(session)
        }
        XCTAssertEqual(secondIdentifier, sessionIdentifier)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [transcriptionID])
        XCTAssertEqual(calls.pauseIDs, [transcriptionID])
        XCTAssertEqual(calls.resumeIDs, [transcriptionID])
        await assertRecorderCount(sttRecorder, equals: 1)

        let state = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(state.phase, .connected)
        XCTAssertEqual(state.provider?.id, snapshot.id)
    }

    func testTtsHandshakePopulatesInventory() async throws {
        let voices = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "liam", name: "Liam", language: "en-GB")
        ]
        let capability = InventoryReportingTtsCapability(voices: voices)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: TtsCapabilityFactory { _ in capability },
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .tts,
            kind: .apple,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .tts, registry: registry, store: providerStore)

        let expectedInventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }
        let populated = await awaitState(sessionRegistry, capability: .tts) { state in
            state.phase == .connected && state.inventory == expectedInventory
        }
        XCTAssertTrue(populated, "Expected TTS handshake to populate inventory before connected phase completes")

        let current = await sessionRegistry.currentState(for: .tts)
        XCTAssertEqual(current.inventory, expectedInventory)
    }

    func testTtsRefreshUsesUpdatedVoicesAfterInvalidation() async throws {
        let initialVoices = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US")
        ]
        let updatedVoices = initialVoices + [
            TTSVoice(id: "liam", name: "Liam", language: "en-GB")
        ]
        let capability = InventoryReportingTtsCapability(voices: initialVoices)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let invalidations = InvocationRecorder<UUID>()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: TtsCapabilityFactory { _ in capability },
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
            ttsVoiceCacheInvalidator: { [capability, invalidations] in
                await invalidations.record(UUID())
                await capability.invalidateCache()
            }
        )

        let snapshot = makeSnapshot(
            capability: .tts,
            kind: .apple,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .tts, registry: registry, store: providerStore)

        let initialInventory = initialVoices.map { CapabilityInventoryItem.ttsVoice($0) }
        let initialLoaded = await awaitState(sessionRegistry, capability: .tts) { state in
            state.phase == .connected && state.inventory == initialInventory
        }
        XCTAssertTrue(initialLoaded)

        await capability.updateVoices(updatedVoices)
        await registry.refreshInventory(capability: .tts)

        let updatedInventory = updatedVoices.map { CapabilityInventoryItem.ttsVoice($0) }
        let updatedLoaded = await awaitState(sessionRegistry, capability: .tts) { state in
            state.phase == .connected && state.inventory == updatedInventory
        }
        XCTAssertTrue(updatedLoaded)
        let invalidationCount = await invalidations.count()
        XCTAssertEqual(invalidationCount, 1)
    }

    func testTransportReconnectTriggersHandshake() async throws {
        let capability = CountingLlmCapability()
        let llmFactory = LlmCapabilityFactory { _ in
            (capability, nil)
        }
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: llmFactory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected)
        let initialCount = await capability.count()
        XCTAssertEqual(initialCount, 1)

        await registry.handleTransportEvent(
            capability: .llm,
            event: .disconnected(RealtimeSessionDisconnection(reason: nil, willRetry: true))
        )

        await registry.handleTransportEvent(
            capability: .llm,
            event: .connected
        )

        let reconnectCount = await capability.count()
        XCTAssertEqual(reconnectCount, 2)
    }

    func testStaleHandshakeFailureDoesNotTearDownNewSession() async throws {
        enum HandshakeError: Error {
            case failed
        }

        let gate = LlmHandshakeGate()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let firstSnapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://provider-a.local"
        )
        let secondSnapshot = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://provider-b.local"
        )

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                if snapshot.id == firstSnapshot.id {
                    return (
                        GatedFailingLlmCapability(
                            snapshot: snapshot,
                            gate: gate
                        ),
                        nil
                    )
                } else {
                    return (TestLlmCapability(), nil)
                }
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        try await applySelection(firstSnapshot, capability: .llm, registry: registry, store: providerStore)
        await gate.awaitRegistration(of: firstSnapshot.id)

        try await applySelection(secondSnapshot, capability: .llm, registry: registry, store: providerStore)
        let connectedSecond = await awaitState(sessionRegistry, capability: .llm) { state in
            state.provider?.id == secondSnapshot.id && state.phase == .connected
        }
        XCTAssertTrue(connectedSecond)

        await gate.fail(id: firstSnapshot.id, error: HandshakeError.failed)
        try await Task.sleep(nanoseconds: 200_000_000)

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.provider?.id, secondSnapshot.id)
        XCTAssertEqual(current.phase, .connected)
    }

    func testServerBackedStartFailureRetriesConnection() async throws {
        actor AttemptTracker {
            private var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }

            func count() -> Int { attempts }
        }

        enum FactoryError: Error {
            case bootFailed
        }

        let tracker = AttemptTracker()
        let llmFactory = LlmCapabilityFactory { snapshot in
            let attempt = await tracker.next()
            if attempt == 1 {
                throw FactoryError.bootFailed
            }
            return (TestLlmCapability(), nil)
        }
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let policy = SessionPolicy(
            reconnectDelay: .zero,
            retryPolicy: .init(delay: .zero)
        )
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: llmFactory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy,
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        let connected = await awaitState(sessionRegistry, capability: .llm) { $0.phase == .connected }
        XCTAssertTrue(connected, "Expected server-backed provider to reconnect after initial failure")
        let attempts = await tracker.count()
        XCTAssertEqual(attempts, 2)
    }

    func testLlmPeriodicProbeFailureEmitsSyntheticDisconnection() async {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy()
        )

        let snapshot = makeSnapshot(
            capability: .llm,
            kind: .serverBacked,
            baseURL: "wss://example.com"
        )
        await registry.updateState(for: .llm) { state in
            state.provider = snapshot
            state.phase = .connected
            state.failure = nil
        }

        let session = LlmSession(
            snapshot: snapshot,
            capability: TestLlmCapability(),
            policy: SessionPolicy()
        )

        await registry._testInjectLlmConnection(
            snapshot: snapshot,
            session: session
        )

        await registry.handleLlmPeriodicProbeFailure(
            session: session,
            snapshot: snapshot,
            error: ProviderError.operationFailed("probe failed")
        )

        let current = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(current.phase, .connecting)
        XCTAssertEqual(current.failure?.displayMessage, "probe failed")

        let hasConnection = await registry._testHasActiveConnection(.llm)
        XCTAssertTrue(hasConnection)
    }

    private func assertRecorderCount<Value: Sendable>(
        _ recorder: InvocationRecorder<Value>,
        equals expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let matched = await waitUntil(timeout: 0.1, pollInterval: 10_000_000) {
            await recorder.count() == expected
        }
        let count = await recorder.count()
        if matched == false {
            XCTFail("Expected invocation count \(expected), got \(count)", file: file, line: line)
        } else {
            XCTAssertEqual(count, expected, file: file, line: line)
        }
    }
}

private func waitUntil(
    timeout: TimeInterval,
    pollInterval: UInt64 = 20_000_000,
    condition: @escaping () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollInterval)
    }
    return await condition()
}

private func waitForValue<T>(
    timeout: TimeInterval,
    pollInterval: UInt64 = 20_000_000,
    producer: @escaping () async -> T?
) async -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = await producer() {
            return value
        }
        try? await Task.sleep(nanoseconds: pollInterval)
    }
    return await producer()
}

private func makeSnapshot(
    capability: Capability,
    kind: ProviderKind,
    baseURL: String = "",
    authKind: AuthKind = .none,
    keychainRef: String = "",
    credentials: String? = nil,
    label: String? = nil,
    id: UUID = UUID(),
    updatedAt: Date = Date(timeIntervalSince1970: 0)
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: capability,
        kind: kind,
        label: label ?? kind.label,
        baseURL: baseURL,
        authKind: authKind,
        keychainRef: keychainRef,
        credentials: credentials,
        updatedAt: updatedAt
    )
}

private actor InvocationRecorder<Value: Sendable> {
    private var storage: [Value] = []

    func record(_ value: Value) {
        storage.append(value)
    }

    func count() -> Int {
        storage.count
    }

    func values() -> [Value] {
        storage
    }

    var recordedValues: [Value] {
        storage
    }
}

private actor SessionStateStreamProbe {
    private var states: [SessionState] = []

    func append(_ state: SessionState) {
        states.append(state)
    }

    func count() -> Int {
        states.count
    }

    func last() -> SessionState? {
        states.last
    }
}



private func awaitState(
    _ registry: CapabilitySessionStateRegistry,
    capability: Capability,
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    predicate: @escaping (SessionState) -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutNanoseconds) / 1_000_000_000)

    while Date() < deadline {
        let state = await registry.currentState(for: capability)
        if predicate(state) {
            return true
        }
        do {
            try await Task.sleep(nanoseconds: 50_000_000)
        } catch {
            return false
        }
    }

    return false
}

extension CapabilitySessionRegistry {
    func _testInjectLlmConnection(
        snapshot: ProviderSnapshot,
        session: LlmSession
    ) async {
        llmConnection = ConnectionEntry(
            id: UUID(),
            snapshot: snapshot,
            sessionTask: Task { session },
            session: session
        )
    }
}

private final actor RecordingUnloadLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private var unloadedModels: [String] = []

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func unloadModel(_ modelID: String) async throws {
        unloadedModels.append(modelID)
    }

    func waitForUnloadCount(_ target: Int, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock().now + timeout
        while unloadedModels.count < target {
            if ContinuousClock().now >= deadline {
                return false
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    func recordedUnloads() -> [String] {
        unloadedModels
    }
}

private final class CountingLlmCapability: LlmCapability, @unchecked Sendable {
    enum CountingError: Error {
        case probeFailed
    }

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    private actor Storage {
        var listModelsCount = 0
        let failureIndices: Set<Int>

        init(failureIndices: Set<Int>) {
            self.failureIndices = failureIndices
        }

        func registerCall() throws {
            listModelsCount += 1
            if failureIndices.contains(listModelsCount) {
                throw CountingError.probeFailed
            }
        }

        func currentCount() -> Int {
            listModelsCount
        }
    }

    private let storage: Storage

    init(failureIndices: Set<Int> = []) {
        storage = Storage(failureIndices: failureIndices)
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await storage.registerCall()
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func count() async -> Int {
        await storage.currentCount()
    }
}

private struct StaticModelsLlmCapability: LlmCapability {
    let models: [String]

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return models.map { LlmModel(id: $0) }
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private struct FailingLlmCapability: LlmCapability {
    let error: ProviderError

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        throw error
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private final actor WarningLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [String]
    private let warning: String
    private var warnings: [UUID: String] = [:]

    init(models: [String], warning: String) {
        self.models = models
        self.warning = warning
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        warnings[request.requestID] = warning
        return models.map { LlmModel(id: $0) }
    }

    func modelListError(for requestID: UUID) async -> String? {
        warnings.removeValue(forKey: requestID)
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private actor LlmHandshakeGate {
    private var continuations: [UUID: CheckedContinuation<[String], Error>] = [:]
    private var registrationWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var registered: Set<UUID> = []

    func wait(for id: UUID) async throws -> [String] {
        registered.insert(id)
        if let waiters = registrationWaiters.removeValue(forKey: id) {
            for waiter in waiters {
                waiter.resume()
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            continuations[id] = continuation
        }
    }

    func awaitRegistration(of id: UUID) async {
        if registered.contains(id) {
            return
        }
        await withCheckedContinuation { continuation in
            registrationWaiters[id, default: []].append(continuation)
        }
    }

    func fail(id: UUID, error: Error) async {
        continuations.removeValue(forKey: id)?.resume(throwing: error)
    }
}

private final class GatedFailingLlmCapability: LlmCapability, @unchecked Sendable {
    private let snapshot: ProviderSnapshot
    private let gate: LlmHandshakeGate

    init(snapshot: ProviderSnapshot, gate: LlmHandshakeGate) {
        self.snapshot = snapshot
        self.gate = gate
    }

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        let models = try await gate.wait(for: snapshot.id)
        return models.map { LlmModel(id: $0) }
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func modelListError(for requestID: UUID) async -> String? {
        _ = requestID
        return nil
    }
}

private final class InventoryReportingLlmCapability: LlmCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [LlmModel]

    init(models: [LlmModel]) {
        self.models = models
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return models
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private final actor FlakyLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private var failuresRemaining: Int
    private var attempts: Int = 0

    init(failuresBeforeSuccess: Int) {
        self.failuresRemaining = failuresBeforeSuccess
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        attempts += 1
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw ProviderError.operationFailed("handshake failed")
        }
        return [LlmModel(id: "llama3")]
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func callCount() async -> Int {
        attempts
    }
}

private final actor InventoryReportingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private let support: STTModelSupport
    private let bufferLimit: Int
    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var pending: [SttSessionEvent] = []

    init(support: STTModelSupport, bufferLimit: Int = 8) {
        self.support = support
        self.bufferLimit = bufferLimit
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try Task.checkCancellation()
        let response = SttModelSupportResponseEvent(requestID: request.requestID, support: support)
        await emit(.modelSupportResponse(response))
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        _ = request
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: SttSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }
}

private struct PauseResumeCalls: Equatable, Sendable {
    var startIDs: [UUID]
    var endIDs: [UUID]
    var pauseIDs: [UUID]
    var resumeIDs: [UUID]
}

private final actor PauseResumeTrackingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private let support: STTModelSupport
    private let bufferLimit: Int
    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var pending: [SttSessionEvent] = []

    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []
    private var pauseIDs: [UUID] = []
    private var resumeIDs: [UUID] = []

    init(support: STTModelSupport, bufferLimit: Int = 8) {
        self.support = support
        self.bufferLimit = bufferLimit
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        await recordListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await recordStart(id: request.transcriptionID)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        await recordEnd(id: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        await recordPause(id: transcriptionID)
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        await recordResume(id: transcriptionID)
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func recordListModels(_ request: SttModelListRequest) async {
        _ = request
        let response = SttModelSupportResponseEvent(requestID: request.requestID, support: support)
        await emit(.modelSupportResponse(response))
    }

    private func recordStart(id: UUID) {
        startIDs.append(id)
    }

    private func recordEnd(id: UUID) {
        endIDs.append(id)
    }

    private func recordPause(id: UUID) {
        pauseIDs.append(id)
    }

    private func recordResume(id: UUID) {
        resumeIDs.append(id)
    }

    private func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: SttSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }

    func calls() -> PauseResumeCalls {
        PauseResumeCalls(
            startIDs: startIDs,
            endIDs: endIDs,
            pauseIDs: pauseIDs,
            resumeIDs: resumeIDs
        )
    }
}

private final actor InventoryReportingTtsCapability: TtsCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private var voices: [TTSVoice]
    private var cachedVoices: [TTSVoice]?
    private let bufferLimit: Int
    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var pending: [TtsSessionEvent] = []

    init(voices: [TTSVoice], bufferLimit: Int = 8) {
        self.voices = voices
        self.bufferLimit = bufferLimit
    }

    func updateVoices(_ voices: [TTSVoice]) {
        self.voices = voices
    }

    func invalidateCache() {
        cachedVoices = nil
    }

    nonisolated func listModels(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        let response = TtsVoiceListResponseEvent(
            requestID: request.requestID,
            voices: await loadVoices()
        )
        await emit(.voiceListResponse(response))
    }

    nonisolated func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        _ = request
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        _ = cancellation
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        _ = paused
        _ = synthesisID
    }

    nonisolated func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func install(continuation: AsyncStream<TtsSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: TtsSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }

    private func loadVoices() -> [TTSVoice] {
        if let cachedVoices {
            return cachedVoices
        }
        cachedVoices = voices
        return voices
    }
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

private struct TestSttCapability: SttCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: SttModelListRequest) async throws {}
    func startTranscribe(_ request: SttTranscriptionRequest) async throws {}
    func endTranscribe(transcriptionID: UUID) async throws {}
    func pauseTranscribe(transcriptionID: UUID) async throws {}
    func resumeTranscribe(transcriptionID: UUID) async throws {}
    func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private struct TestTtsCapability: TtsCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: TtsModelListRequest) async throws {}
    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}
    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        _ = paused
        _ = synthesisID
    }
    func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
