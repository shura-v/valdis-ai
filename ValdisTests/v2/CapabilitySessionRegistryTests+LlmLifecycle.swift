import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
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
                return (CapabilityRegistryTestLlmCapability(), nil)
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
                return (CapabilityRegistryTestLlmCapability(), nil)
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

}
