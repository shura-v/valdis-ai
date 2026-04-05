import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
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
}
