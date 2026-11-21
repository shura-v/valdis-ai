import XCTest
@testable import Valdis

private extension CapabilitySessionRegistry {
    func exerciseOverlappingEnsureAndReconnect(_ provider: ProviderSnapshot) async throws {
        // Оба вызова доходят до await transition.value на акторе реестра, пока сам transition ещё не может начаться.
        let ordinary = Task<Void, Error>.immediate { try await ensureSession(for: .llm) }
        let transition = ensureSessionTasks[.llm]
        XCTAssertNotNil(transition, "Обычная проверка зарегистрировала переход")
        let recovery = Task<Void, Error>.immediate { try await ensureLlmConnection(snapshot: provider, reconnect: true) }
        XCTAssertEqual(ensureSessionTasks[.llm], transition, "Восстановление присоединилось к тому же переходу")
        XCTAssertEqual(pendingLlmReconnect, provider, "Запрос на переподключение зарегистрирован до завершения проверки")
        try await ordinary.value
        try await recovery.value
    }
}

private struct ShutdownGatedLlmTransport: TransportConnection {
    let policy = SessionPolicy()
    let waitForRelease: @Sendable () async -> Void

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.yield(.disconnected(.init(reason: nil, willRetry: false)))
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> { AsyncStream { $0.finish() } }
    func send(_ command: TransportCommand) async throws {}
    func cancel(id: TransportCancellation) {}
    func shutdown() async { await waitForRelease() }
}

extension CapabilitySessionRegistryTests {
    func testClearingSelectionDuringPersistentLlmReconnectFinishesIdle() async throws {
        let provider = makeSnapshot(capability: .llm, kind: .serverBacked, baseURL: "wss://fixture.invalid")
        let state = CapabilitySessionStateRegistry()
        let providers = ProviderSnapshotStore()
        let attempts = InvocationRecorder<ProviderSnapshot>()
        let shuttingDown = expectation(description: "Старая сессия завершает работу транспорта")
        let release = AsyncStream<Void>.makeStream()
        let transport = ShutdownGatedLlmTransport {
            shuttingDown.fulfill()
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let registry = CapabilitySessionRegistry(
            sessionRegistry: state,
            llmFactory: .init { snapshot in
                await attempts.record(snapshot)
                return (CapabilityRegistryTestLlmCapability(), transport)
            },
            sttFactory: .unsupported, ttsFactory: .unsupported, policy: .init(periodicProbeInterval: nil),
            providerInstances: .test(store: providers), storageSelections: .noop
        )
        try await applySelection(provider, capability: .llm, registry: registry, store: providers)
        let failed = await awaitState(state, capability: .llm) { $0.phase == .failed }
        XCTAssertTrue(failed)

        let reconnect = Task<Void, Never> { await registry.ensurePersistentConnections() }
        await fulfillment(of: [shuttingDown], timeout: 5)
        let draining = await state.currentState(for: .llm)
        XCTAssertEqual(draining.phase, .disconnecting)
        XCTAssertEqual(draining.failure?.reason, .explicitReset)
        let clear = Task<Void, Error> { try await registry.applySelectionRecord(nil, capability: .llm) }
        let cleared = await waitUntil(timeout: 3) { await registry.selectedLlmProvider == nil }
        XCTAssertTrue(cleared)
        release.continuation.finish()
        await reconnect.value
        try await clear.value

        let final = await state.currentState(for: .llm)
        let session = await registry.sessionForLlm()
        let calls = await attempts.recordedValues
        XCTAssertEqual(final.phase, .idle)
        XCTAssertNil(final.provider)
        XCTAssertNil(session)
        XCTAssertEqual(calls, [provider])
    }

    func testSelectionUsesLatestProviderSettingsAfterOldSessionDrains() async throws {
        let a = makeProviderSnapshot(kind: .http, baseURL: "https://a.invalid/v1")
        let b = makeProviderSnapshot(kind: .http, baseURL: "https://b.invalid/v1")
        var edited = b
        edited.baseURL = "https://edited.invalid/v1"
        let latest = edited
        let state = CapabilitySessionStateRegistry(), created = InvocationRecorder<ProviderSnapshot>()
        let registry = CapabilitySessionRegistry(sessionRegistry: state, llmFactory: .init { snapshot in
            await created.record(snapshot)
            return (HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: snapshot.baseURL),
                                      transport: AnyLanguageModelFixtureTransport(responses: [#"{"data":[{"id":"fixture"}]}"#])), nil)
        }, sttFactory: .unsupported, ttsFactory: .unsupported, policy: .init(periodicProbeInterval: nil))
        try await registry.ensureLlmConnection(snapshot: a)
        let active = await registry.sessionForLlm()
        let session = try XCTUnwrap(active)
        let publishing = expectation(description: "A is publishing"), release = AsyncStream<Void>.makeStream()
        let conversation = UUID(), response = UUID()
        let turn = Task<Void, Error> { () async throws -> Void in
            try await session.runHttpTurn(conversationID: conversation, responseID: response) { _, _ in
                .cancelled(.init(conversationID: conversation, responseID: response, updatedAt: .now))
            } finish: { _ in
                publishing.fulfill()
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
            }
        }
        await fulfillment(of: [publishing], timeout: 5)
        let select = Task<Void, Error> { try await registry.ensureLlmConnection(snapshot: b) }
        let draining = await awaitState(state, capability: .llm) { $0.phase == .disconnecting }
        XCTAssertTrue(draining)
        let edit = Task<Void, Error> { try await registry.ensureLlmConnection(snapshot: latest) }
        let observed = await waitUntil(timeout: 3) { await registry.selectedLlmProvider == latest }
        XCTAssertTrue(observed)
        let before = await created.recordedValues
        XCTAssertEqual(before, [a])
        release.continuation.finish()
        try await turn.value
        try await select.value
        try await edit.value
        let connected = await awaitState(state, capability: .llm) { $0.phase == .connected && $0.provider == latest }
        let after = await created.recordedValues
        XCTAssertTrue(connected)
        XCTAssertEqual(after, [a, latest])
    }

    func testReconnectOverlappingOrdinaryEnsureRecoversFailedPersistentConnection() async throws {
        try await checkOverlappingRecovery(recovered: false)
    }

    func testOverlappingReconnectLeavesRecoveredPersistentConnectionInPlace() async throws {
        try await checkOverlappingRecovery(recovered: true)
    }

    private func checkOverlappingRecovery(recovered: Bool) async throws {
        let provider = makeProviderSnapshot(kind: .serverBacked, baseURL: "wss://fixture.invalid"), state = CapabilitySessionStateRegistry()
        let attempts = InvocationRecorder<ProviderSnapshot>()
        let registry = CapabilitySessionRegistry(sessionRegistry: state, llmFactory: .init { snapshot in
            await attempts.record(snapshot)
            return (CapabilityRegistryTestLlmCapability(), InertTransportConnection())
        }, sttFactory: .unsupported, ttsFactory: .unsupported, policy: .init(periodicProbeInterval: nil))
        try await registry.ensureLlmConnection(snapshot: provider)
        let old = await registry.sessionForLlm()
        XCTAssertNotNil(old)
        await state.updateState(for: .llm) { $0.phase = .failed }
        // Контроль: тот же запрос reconnect доходит до реестра после восстановления транспорта.
        if recovered { await state.updateState(for: .llm) { $0.phase = .connected } }
        try await registry.exerciseOverlappingEnsureAndReconnect(provider)
        let current = await registry.sessionForLlm(), calls = await attempts.recordedValues
        XCTAssertEqual(calls.count, recovered ? 1 : 2, "Число фактических попыток подключения")
        XCTAssertNotNil(current, "После восстановления у реестра есть сессия")
        XCTAssertEqual(old === current, recovered)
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
            kind: .http,
            baseURL: "https://primary.invalid/v1"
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
            kind: .http,
            baseURL: "https://primary.invalid/v1"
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
            kind: .http,
            baseURL: "https://primary.invalid/v1"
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
            kind: .http,
            baseURL: "https://primary.invalid/v1"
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

        let snapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")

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

        let snapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")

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

        let snapshot = makeSnapshot(capability: .llm, kind: .http, baseURL: "https://primary.invalid/v1")
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)

        let recovered = await waitUntil(timeout: 3) {
            let state = await sessionRegistry.currentState(for: .llm)
            return state.phase == .connected
        }

        XCTAssertTrue(recovered, "Expected handshake failures for local providers to recover automatically")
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
        let error = AppError(
            code: .provider(.capabilityUnavailable),
            details: AppErrorDetails([
                "provider_reason": ProviderDefaults.LLM.Apple.unavailableErrorMessage
            ])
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
        XCTAssertEqual(state.failure?.displayMessage, error.userFacingMessage)
    }

}
