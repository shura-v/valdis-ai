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

        let llmSelection = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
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

    func testOllamaSkippedWhenBaseURLMissing() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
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
                return (CapabilityRegistryTestLlmCapability(), nil)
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
                return (CapabilityRegistryTestLlmCapability(), nil)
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

    func testOpenAICompatibleDoesNotSkipWhenCredentialsMissing() async throws {
        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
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
            label: "OpenAI Compatible",
            baseURL: ProviderDefaults.LLM.OpenAICompatible.customBaseURL,
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(timeIntervalSince1970: 0),
            params: ProviderInstanceParams(openAICompatibleKind: "openai-compatible")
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
                return (CapabilityRegistryTestLlmCapability(), nil)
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

    func testAnthropicFailsWhenStoredCredentialsCannotBeRead() async throws {
        struct StubError: Error {}

        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            keychain: KeychainClient(readToken: { _ in
                throw StubError()
            }),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = makeSnapshot(
            capability: .llm,
            kind: .anthropic,
            baseURL: ProviderDefaults.LLM.Anthropic.baseURL,
            authKind: .bearer,
            keychainRef: "kc.anthropic.test",
            credentials: nil
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertEqual(state.phase, .failed)
        XCTAssertEqual(state.provider?.id, llmSelection.id)
        XCTAssertEqual(state.failure?.appError?.code, .provider(.credentialUnavailable))
        let invocations = await llmRecorder.recordedValues
        XCTAssertTrue(invocations.isEmpty)
    }

    func testOllamaStillConnectsWhenStoredCredentialsCannotBeRead() async throws {
        struct StubError: Error {}

        let llmRecorder = InvocationRecorder<ProviderSnapshot>()
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()

        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { snapshot in
                await llmRecorder.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), nil)
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            keychain: KeychainClient(readToken: { _ in
                throw StubError()
            }),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let llmSelection = makeSnapshot(
            capability: .llm,
            kind: .ollama,
            baseURL: "http://ollama.local",
            authKind: .bearer,
            keychainRef: "kc.ollama.test",
            credentials: nil
        )

        try await registry.ensureLlmConnection(snapshot: llmSelection)

        let state = await sessionRegistry.currentState(for: .llm)
        XCTAssertNotEqual(state.failure?.appError?.code, .provider(.credentialUnavailable))
        await assertRecorderCount(llmRecorder, equals: 1)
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

        let snapshot = makeSnapshot(capability: .llm, kind: .ollama, baseURL: "http://ollama.local")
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
