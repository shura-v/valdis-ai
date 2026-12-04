import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
    func testSttHandshakeAndPeriodicProbeUseReadySelectedResourceWithoutListModels() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "large"])
        let capability = InventoryReportingSttCapability(support: support)
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { _ in capability },
            ttsFactory: .unsupported,
            policy: SessionPolicy(periodicProbeInterval: nil),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop,
        )

        let snapshot = makeSnapshot(
            capability: .stt,
            kind: .whisper,
            baseURL: "https://example.com"
        )

        try await applySelection(
            snapshot,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "large"
        )

        let expectedInventory = [CapabilityInventoryItem.sttModel(id: "large", isDefault: false)]
        let populated = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .connected && state.inventory == expectedInventory
        }
        XCTAssertTrue(populated, "Expected ready selected STT resource to connect")

        let current = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(current.inventory, expectedInventory)
        XCTAssertEqual(current.selectedResourceHealth, .ready)
        let healthResourceIDs = await capability.recordedHealthResourceIDs()
        XCTAssertEqual(healthResourceIDs, ["large"])
        let listModelsCount = await capability.recordedListModelsCount()
        XCTAssertEqual(listModelsCount, 0)

        await registry.performPeriodicProbe(for: .stt)

        let probeHealthResourceIDs = await capability.recordedHealthResourceIDs()
        XCTAssertEqual(probeHealthResourceIDs, ["large", "large"])
        let probeListModelsCount = await capability.recordedListModelsCount()
        XCTAssertEqual(probeListModelsCount, 0)
        let stateAfterProbe = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(stateAfterProbe.phase, .connected)
    }

    func testSttHandshakeRequiresProvisioningRemainsDistinct() async throws {
        let result = try await sttHandshakeFailure(
            healthResponse: .health(.requiresProvisioning),
            resourceID: "remote-model"
        )

        XCTAssertEqual(result.state.failure?.appError?.code, .stt(.modelNotInstalled))
        XCTAssertEqual(result.state.selectedResourceHealth, .requiresProvisioning)
        XCTAssertEqual(result.healthResourceIDs, ["remote-model"])
    }

    func testExplicitSttHealthRefreshRestoresConnectionAfterProvisioning() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base"])
        let capability = InventoryReportingSttCapability(
            support: support,
            healthResponse: .health(.requiresProvisioning)
        )
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { _ in capability },
            ttsFactory: .unsupported,
            policy: SessionPolicy(periodicProbeInterval: nil),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )
        let snapshot = makeSnapshot(capability: .stt, kind: .whisper)

        try await applySelection(
            snapshot,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "base"
        )
        let failed = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .failed && state.selectedResourceHealth == .requiresProvisioning
        }
        XCTAssertTrue(failed)

        await capability.setHealthResponse(.health(.ready))
        await registry.refreshSttHealth()

        let restored = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(restored.phase, .connected)
        XCTAssertNil(restored.failure)
        XCTAssertEqual(restored.selectedResourceHealth, .ready)
    }

    func testSttHandshakeUnavailableRemainsDistinct() async throws {
        let result = try await sttHandshakeFailure(
            healthResponse: .health(.unavailable),
            resourceID: "removed-model"
        )

        XCTAssertEqual(result.state.failure?.appError?.code, .stt(.modelUnavailable))
        XCTAssertEqual(result.state.selectedResourceHealth, .unavailable)
        XCTAssertEqual(
            result.state.failure?.appError?.details?.entries["resource_id"],
            "removed-model"
        )
        XCTAssertEqual(
            result.state.failure?.appError?.details?.entries["provider_kind"],
            ProviderKind.whisper.rawValue
        )
        XCTAssertEqual(result.healthResourceIDs, ["removed-model"])
    }

    func testSttHandshakePreservesProviderHealthError() async throws {
        let providerError = AppError(
            code: .provider(.operationFailed),
            details: AppErrorDetails(["provider_reason": "catalog failed"])
        )
        let result = try await sttHandshakeFailure(
            healthResponse: .failure(providerError),
            resourceID: "remote-model"
        )

        XCTAssertEqual(result.state.failure?.appError, providerError)
        XCTAssertNil(result.state.selectedResourceHealth)
        XCTAssertEqual(result.healthResourceIDs, ["remote-model"])
    }

    func testSttCatalogFailurePreservesReadyLocalSession() async throws {
        let catalogError = AppError(code: .network(.unreachable))
        let capability = InventoryReportingSttCapability(
            support: .empty,
            listModelsError: catalogError
        )
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { _ in capability },
            ttsFactory: .unsupported,
            policy: SessionPolicy(periodicProbeInterval: nil),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )
        let snapshot = makeSnapshot(capability: .stt, kind: .whisper)

        try await applySelection(
            snapshot,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "local-model"
        )
        let connected = await awaitState(sessionRegistry, capability: .stt) {
            $0.phase == .connected
        }
        XCTAssertTrue(connected)

        await registry.refreshInventory(capability: .stt)

        let refreshed = await sessionRegistry.currentState(for: .stt)
        XCTAssertEqual(refreshed.phase, .connected)
        XCTAssertNil(refreshed.failure)
        XCTAssertEqual(refreshed.selectedResourceHealth, .ready)
        XCTAssertEqual(refreshed.catalogFailure, catalogError)
        XCTAssertEqual(
            refreshed.inventory,
            [.sttModel(id: "local-model", isDefault: false)]
        )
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
            policy: SessionPolicy(periodicProbeInterval: nil),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let snapshot = makeSnapshot(
            capability: .stt,
            kind: .whisper,
            baseURL: "https://example.com"
        )

        try await applySelection(
            snapshot,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: "preferred"
        )

        let connected = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .connected
        }
        XCTAssertTrue(connected)

        let sessionIdentifier = try await registry.withSttSession { session, _ in
            let events = await session.transcriptionEvents()
            try await session.startTranscribe(
                SttTranscriptionRequest(
                    modelID: "preferred",
                    params: STTParams()
                )
            )
            var iterator = events.makeAsyncIterator()
            let started = await iterator.next()
            XCTAssertEqual(started, .started)
            try await session.pauseTranscribe()
            try await session.resumeTranscribe()
            return ObjectIdentifier(session)
        }

        let secondIdentifier = try await registry.withSttSession { session, _ in
            ObjectIdentifier(session)
        }
        XCTAssertEqual(secondIdentifier, sessionIdentifier)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
        XCTAssertEqual(calls.pauseCount, 1)
        XCTAssertEqual(calls.resumeCount, 1)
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

    func testTtsHandshakePublishesInventoryAtomicallyWithConnectedPhase() async throws {
        let voices = [
            TTSVoice(id: "isha", name: "Isha (Premium)", language: "en-IN")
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

        let expectedInventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }
        let updatesStream = await sessionRegistry.observe(capability: .tts, replayCurrent: true)
        var iterator = updatesStream.makeAsyncIterator()
        let initialState = await iterator.next()
        XCTAssertEqual(initialState?.phase, .idle)

        let snapshot = makeSnapshot(
            capability: .tts,
            kind: .apple,
            baseURL: ""
        )
        try await applySelection(snapshot, capability: .tts, registry: registry, store: providerStore)

        var observedStates: [SessionState] = []
        while let state = await iterator.next() {
            observedStates.append(state)
            if state.phase == .connected {
                break
            }
        }

        XCTAssertFalse(
            observedStates.contains { $0.phase == .connecting && $0.inventory.isEmpty == false },
            "TTS handshake must not emit an intermediate .connecting state with populated inventory"
        )
        XCTAssertEqual(observedStates.last?.phase, .connected)
        XCTAssertEqual(observedStates.last?.inventory, expectedInventory)
    }

    func testTtsHandshakeUsesCapabilitySupportedLanguages() async throws {
        let voices = [
            TTSVoice(id: "serena", name: "Serena", language: ""),
            TTSVoice(id: "ryan", name: "Ryan", language: "")
        ]
        let capability = InventoryReportingTtsCapability(
            voices: voices,
            supportedLanguages: ["en", "ru"]
        )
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
            kind: .ttsKit,
            baseURL: ""
        )

        try await applySelection(snapshot, capability: .tts, registry: registry, store: providerStore)

        let populated = await awaitState(sessionRegistry, capability: .tts) { state in
            state.phase == .connected && state.supportedLanguages == ["en", "ru"]
        }
        XCTAssertTrue(populated, "Expected TTS handshake to use capability supported languages")

        let current = await sessionRegistry.currentState(for: .tts)
        XCTAssertEqual(current.supportedLanguages, ["en", "ru"])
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

    func testWithTtsSessionWithoutActiveConnectionReturnsScopedTtsError() async throws {
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: SessionPolicy(),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )

        let snapshot = makeSnapshot(
            capability: .tts,
            kind: .apple,
            baseURL: "https://example.com"
        )

        do {
            try await applySelection(snapshot, capability: .tts, registry: registry, store: providerStore)
            XCTFail("Expected unsupported TTS selection to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .tts(.capabilityUnavailable))
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }

        do {
            try await registry.withTtsSession { _, _ in }
            XCTFail("Expected withTtsSession to fail without active connection")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .tts(.capabilityUnavailable))
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }
    }

    private func sttHandshakeFailure(
        healthResponse: TestSttHealthResponse,
        resourceID: String
    ) async throws -> (state: SessionState, healthResourceIDs: [String]) {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base"])
        let capability = InventoryReportingSttCapability(
            support: support,
            healthResponse: healthResponse
        )
        let sessionRegistry = CapabilitySessionStateRegistry()
        let providerStore = ProviderSnapshotStore()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: .unsupported,
            sttFactory: SttCapabilityFactory { _ in capability },
            ttsFactory: .unsupported,
            policy: SessionPolicy(periodicProbeInterval: nil),
            providerInstances: .test(store: providerStore),
            storageSelections: .noop
        )
        let snapshot = makeSnapshot(capability: .stt, kind: .whisper)

        try await applySelection(
            snapshot,
            capability: .stt,
            registry: registry,
            store: providerStore,
            resourceID: resourceID
        )

        let failed = await awaitState(sessionRegistry, capability: .stt) { state in
            state.phase == .failed
        }
        XCTAssertTrue(failed, "Expected non-ready STT resource health to fail the handshake")
        let state = await sessionRegistry.currentState(for: .stt)
        let healthResourceIDs = await capability.recordedHealthResourceIDs()
        return (state, healthResourceIDs)
    }
}
