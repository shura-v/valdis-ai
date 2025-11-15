import Foundation
import Logging
import XCTestDynamicOverlay

enum CapabilitySessionRegistryError: Error, Equatable {
    case capabilityNotConfigured(Capability)
}

enum CapabilitySessionRegistryEvent: Equatable, Sendable {
    case activeProviderChanged(capability: Capability, provider: ProviderSnapshot?)
    case willDisconnect(
        capability: Capability,
        provider: ProviderSnapshot,
        reason: SessionDisconnectReason
    )
}

struct CapabilitySessionRegistryClient: Sendable {
    var events: @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>
    var sessionEvents: @Sendable () async -> AsyncStream<SessionEvent>
    var reset: @Sendable (Capability) async -> Void
}

extension CapabilitySessionRegistryClient {
    static let unimplemented = Self(
        events: {
            XCTFail("CapabilitySessionRegistryClient.events is unimplemented")
            return AsyncStream<CapabilitySessionRegistryEvent> { continuation in
                continuation.finish()
            }
        },
        sessionEvents: {
            XCTFail("CapabilitySessionRegistryClient.sessionEvents is unimplemented")
            return AsyncStream<SessionEvent> { continuation in
                continuation.finish()
            }
        },
        reset: { _ in
            XCTFail("CapabilitySessionRegistryClient.reset is unimplemented")
        }
    )

    static func live(registry: CapabilitySessionRegistry) -> Self {
        Self(
            events: {
                await registry.events()
            },
            sessionEvents: {
                await registry.sessionEvents()
            },
            reset: { capability in
                await registry.reset(capability: capability)
            }
        )
    }
}

actor CapabilitySessionRegistry {
    struct ConnectionEntry<Session: Sendable>: Sendable {
        let id: UUID
        var snapshot: ProviderSnapshot
        var sessionTask: Task<Session, Error>
        var session: Session?
    }

    let llmFactory: LlmCapabilityFactory
    let sttFactory: SttCapabilityFactory
    let ttsFactory: TtsCapabilityFactory
    let policy: SessionPolicy
    let logger: Logger
    let providerInstances: StorageProviderInstancesClient
    let storageSelections: StorageSelectionClient
    private let observeStorage: Bool
    nonisolated(unsafe) private var bootstrapTask: Task<Void, Never>?

    var selectedLlmProvider: ProviderSnapshot?
    var selectedSttProvider: ProviderSnapshot?
    var selectedTtsProvider: ProviderSnapshot?
    var selectionRecords: [Capability: RoleSelectionRecord?] = [:]
    var providerInventories: [Capability: [ProviderSnapshot]] = [:]
    var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]
    let sessionStateRegistry: CapabilitySessionStateRegistry
    var llmConnection: ConnectionEntry<LlmSession>?
    var sttConnection: ConnectionEntry<SttSession>?
    var ttsConnection: ConnectionEntry<TtsSession>?
    var transportMonitorTasks: [Capability: Task<Void, Never>] = [:]
    var pendingRehandshake: [Capability: Bool] = [:]
    var llmHandshakeRetryTask: Task<Void, Never>?
    var periodicProbeTasks: [Capability: Task<Void, Never>] = [:]
    var selectionObservationTasks: [Capability: Task<Void, Never>] = [:]
    var providerObservationTasks: [Capability: Task<Void, Never>] = [:]
    var selectionObserverReady: Set<Capability> = []
    var providerObserverReady: Set<Capability> = []
    var bootstrapContinuations: [CheckedContinuation<Void, Never>] = []

    init(
        sessionRegistry: CapabilitySessionStateRegistry = CapabilitySessionStateRegistry(),
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy,
        providerInstances: StorageProviderInstancesClient = .noop,
        storageSelections: StorageSelectionClient = .noop,
        logger: Logger = Logger(label: "CapabilitySessions"),
        observeStorage: Bool = true
    ) {
        self.llmFactory = llmFactory
        self.sttFactory = sttFactory
        self.ttsFactory = ttsFactory
        self.policy = policy
        self.sessionStateRegistry = sessionRegistry
        self.logger = logger
        self.storageSelections = storageSelections
        self.providerInstances = providerInstances
        self.observeStorage = observeStorage
        self.bootstrapTask = nil

        if observeStorage {
            bootstrapTask = Task { [weak self] in
                guard let self else { return }
                await self.bootstrapSelectionObservers()
            }
        }
    }

    deinit {
        bootstrapTask?.cancel()
        observers.values.forEach { $0.finish() }
        observers.removeAll()
        periodicProbeTasks.values.forEach { $0.cancel() }
        periodicProbeTasks.removeAll()
        selectionObservationTasks.values.forEach { $0.cancel() }
        selectionObservationTasks.removeAll()
        providerObservationTasks.values.forEach { $0.cancel() }
        providerObservationTasks.removeAll()
    }

    func events() -> AsyncStream<CapabilitySessionRegistryEvent> {
        AsyncStream { continuation in
            let id = UUID()
            Task { self.addObserver(id: id, continuation: continuation) }
        }
    }

    func _testAwaitBootstrap() async {
        guard observeStorage, let bootstrapTask else { return }
        await bootstrapTask.value
        await bootstrapReady()
    }

    private func bootstrapReady() async {
        if selectionObserverReady.count == Capability.allCases.count &&
            providerObserverReady.count == Capability.allCases.count {
            return
        }
        await withCheckedContinuation { continuation in
            bootstrapContinuations.append(continuation)
        }
    }

    func markSelectionObserverReady(_ capability: Capability) {
        selectionObserverReady.insert(capability)
        notifyBootstrapContinuationsIfNeeded()
    }

    func markProviderObserverReady(_ capability: Capability) {
        providerObserverReady.insert(capability)
        notifyBootstrapContinuationsIfNeeded()
    }

    private func notifyBootstrapContinuationsIfNeeded() {
        guard selectionObserverReady.count == Capability.allCases.count,
              providerObserverReady.count == Capability.allCases.count else { return }
        let waiters = bootstrapContinuations
        bootstrapContinuations.removeAll()
        for continuation in waiters {
            continuation.resume()
        }
    }

    func selectedProvider(for capability: Capability) -> ProviderSnapshot? {
        switch capability {
        case .llm:
            return selectedLlmProvider
        case .stt:
            return selectedSttProvider
        case .tts:
            return selectedTtsProvider
        }
    }

    func setSelectedProvider(_ provider: ProviderSnapshot?, capability: Capability) {
        switch capability {
        case .llm:
            selectedLlmProvider = provider
        case .stt:
            selectedSttProvider = provider
        case .tts:
            selectedTtsProvider = provider
        }
    }

    func applySelectionRecord(_ record: RoleSelectionRecord?, capability: Capability) async throws {
        selectionRecords[capability] = record
        logger.info(
            "registry_selection_received",
            metadata: [
                "capability": .string(capability.rawValue),
                "instanceId": .string(record?.instanceId.uuidString ?? "nil"),
                "resourceId": .string(record?.resourceID ?? "nil")
            ]
        )
        let provider = await resolveProvider(from: record)
        setSelectedProvider(provider, capability: capability)

        try await ensureSession(for: capability)

        let snapshots = providerInventories[capability] ?? []
        await refreshSelectionFromInventory(
            capability: capability,
            snapshots: snapshots,
            forceNilOnMissing: false
        )
    }

    func reset(capability: Capability) async {
        switch capability {
        case .llm:
            await teardownLlmConnection(reason: .explicitReset)
        case .stt:
            await teardownSttConnection(reason: .explicitReset)
        case .tts:
            await teardownTtsConnection(reason: .explicitReset)
        }
    }

    func withLlmSession<R>(
        _ body: @Sendable (LlmSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = llmConnection else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }
        guard let session = await resolveSession(from: entry) else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }
        let state = await sessionStateRegistry.currentState(for: .llm)
        return try await body(session, state)
    }

    func withSttSession<R>(
        _ body: @Sendable (SttSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = sttConnection else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        guard let session = await resolveSession(from: entry) else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        let state = await sessionStateRegistry.currentState(for: .stt)
        return try await body(session, state)
    }

    func withTtsSession<R>(
        _ body: @Sendable (TtsSession, SessionState) async throws -> R
    ) async throws -> R {
        guard let entry = ttsConnection else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        guard let session = await resolveSession(from: entry) else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        let state = await sessionStateRegistry.currentState(for: .tts)
        return try await body(session, state)
    }

    func withHistorySession(_ body: @Sendable (HistorySession) async -> Void) async {
        guard let session = await sessionForHistory() else { return }
        await body(session)
    }
}

extension CapabilitySessionRegistry {
    func addObserver(
        id: UUID,
        continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    ) {
        continuation.onTermination = { @Sendable _ in
            Task { await self.removeObserver(id: id) }
        }

        observers[id] = continuation

        for capability in Capability.allCases {
            let provider = selectedProvider(for: capability)
            continuation.yield(.activeProviderChanged(capability: capability, provider: provider))
        }
    }

    func sessionEvents() async -> AsyncStream<SessionEvent> {
        await sessionStateRegistry.observe()
    }

    func removeObserver(id: UUID) {
        observers.removeValue(forKey: id)
    }

    func markConnectionReady(capability: Capability) async {
        if capability == .llm {
            cancelLlmHandshakeRetry()
        }
        await updateState(for: capability) { state in
            state.phase = .connected
            state.failure = nil
        }
        let currentState = await sessionStateRegistry.currentState(for: capability)
        logger.info(
            "capability_connection_ready",
            metadata: [
                "capability": .string(capability.rawValue),
                "providerID": .string(currentState.provider?.id.uuidString ?? "nil")
            ]
        )
        await schedulePeriodicProbe(for: capability, immediate: false)
    }

    func cancelLlmHandshakeRetry() {
        llmHandshakeRetryTask?.cancel()
        llmHandshakeRetryTask = nil
    }

    func scheduleLlmHandshakeRetry() {
        llmHandshakeRetryTask?.cancel()
        let delay = policy.retryPolicy.delay
        llmHandshakeRetryTask = Task { [weak self] in
            guard let self else { return }
            if delay > .zero {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
            }
            await self.runLlmHandshakeRetry()
        }
    }

    func runLlmHandshakeRetry() async {
        defer { llmHandshakeRetryTask = nil }
        if let entry = llmConnection,
           let session = await resolveSession(from: entry) {
            await performLlmHandshake(
                session: session,
                snapshot: entry.snapshot
            )
        } else {
            do {
                try await ensureSession(for: .llm)
            } catch {
                logger.error(
                    "llm_handshake_retry_failed",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
    }

    func schedulePeriodicProbe(for capability: Capability, immediate: Bool) async {
        guard let interval = policy.periodicProbeInterval, interval > .zero else {
            cancelPeriodicProbe(for: capability)
            return
        }

        periodicProbeTasks[capability]?.cancel()

        let task = Task { [weak self] in
            guard let self else { return }

            if immediate {
                await self.performPeriodicProbe(for: capability)
            }

            while Task.isCancelled == false {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }

                if Task.isCancelled { return }
                await self.performPeriodicProbe(for: capability)
            }
        }

        periodicProbeTasks[capability] = task
    }

    func cancelPeriodicProbe(for capability: Capability) {
        periodicProbeTasks[capability]?.cancel()
        periodicProbeTasks.removeValue(forKey: capability)
    }


    func performPeriodicProbe(for capability: Capability) async {
        switch capability {
        case .llm:
            guard selectedLlmProvider != nil else {
                cancelPeriodicProbe(for: .llm)
                return
            }
            if let entry = llmConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    _ = try await session.listModels(LlmModelListRequest(requestID: UUID()))
                } catch {
                    await handleLlmPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
                    )
                }
            } else {
                _ = try? await ensureSession(for: .llm)
            }

        case .stt:
            guard selectedSttProvider != nil else {
                cancelPeriodicProbe(for: .stt)
                return
            }
            if let entry = sttConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    try await session.listModels(SttModelListRequest(requestID: UUID()))
                } catch {
                    await handleSttPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error,
                        connectionEntry: entry
                    )
                }
            } else {
                try? await ensureSession(for: .stt)
            }

        case .tts:
            guard selectedTtsProvider != nil else {
                cancelPeriodicProbe(for: .tts)
                return
            }
            if let entry = ttsConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    try await session.listModels(TtsModelListRequest(requestID: UUID()))
                } catch {
                    await handleTtsPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error,
                        connectionEntry: entry
                    )
                }
            } else {
                _ = try? await ensureSession(for: .tts)
            }

        }
    }

    func ensureSession(for capability: Capability) async throws {
        switch capability {
        case .llm:
            try await ensureLlmConnection(snapshot: selectedLlmProvider)
        case .stt:
            try await ensureSttConnection(snapshot: selectedSttProvider)
        case .tts:
            try await ensureTtsConnection(snapshot: selectedTtsProvider)
        }
    }

    private func resolveProvider(from record: RoleSelectionRecord?) async -> ProviderSnapshot? {
        guard
            let record,
            record.instanceId != IdGenerator.null
        else {
            return nil
        }
        return await providerInstances.snapshot(record.instanceId)
    }

    func resolveSession<Session>(from entry: ConnectionEntry<Session>) async -> Session? {
        if let session = entry.session {
            return session
        }
        return try? await entry.sessionTask.value
    }

    @discardableResult
    func updateState(
        for capability: Capability,
        _ mutation: @Sendable (inout SessionState) -> Void
    ) async -> SessionState {
        await sessionStateRegistry.updateState(
            for: capability,
            mutation: mutation
        )
    }

    func startTransportObserver(
        capability: Capability,
        transport: any TransportConnection
    ) {
        stopTransportObserver(for: capability)
        transportMonitorTasks[capability] = Task { [weak self] in
            guard let self else { return }
            let events = transport.events()
            for await event in events {
                guard Task.isCancelled == false else { break }
                await self.handleTransportEvent(
                    capability: capability,
                    event: event
                )
            }
        }
    }

    func stopTransportObserver(for capability: Capability) {
        guard let task = transportMonitorTasks.removeValue(forKey: capability) else { return }
        task.cancel()
        logger.debug(
            "transport_monitor_stopped",
            metadata: ["capability": .string(capability.rawValue)]
        )
    }

    func handleTransportEvent(
        capability: Capability,
        event: RealtimeSessionEvent
    ) async {
        if case .message = event {
            return
        }

        await updateState(for: capability) { state in
            switch event {
            case .connected:
                if state.phase != .connected {
                    state.phase = .connecting
                }
                state.failure = nil

            case let .disconnected(disconnection):
                state.phase = disconnection.willRetry ? .connecting : .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: disconnection.reason,
                    occurredAt: .now
                )

            case let .failure(failure):
                state.phase = .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: failure.error.message,
                    occurredAt: .now
                )
            case .message:
                break
            }
        }

        var shouldRehandshake = false
        switch event {
        case .connected:
            if capability == .llm,
               consumePendingRehandshake(for: .llm) {
                shouldRehandshake = true
            }
        case .disconnected:
            if capability == .llm {
                markRehandshakePending(.llm)
            }
        case .failure:
            if capability == .llm {
                markRehandshakePending(.llm)
            }
        case .message:
            break
        }

        if shouldRehandshake {
            await rehandshakeLlmConnection()
        }
    }

    func markRehandshakePending(_ capability: Capability) {
        pendingRehandshake[capability] = true
    }

    func consumePendingRehandshake(for capability: Capability) -> Bool {
        guard pendingRehandshake[capability] == true else { return false }
        pendingRehandshake.removeValue(forKey: capability)
        return true
    }

    func emitSyntheticDisconnection(
        capability: Capability,
        reason: String?,
        willRetry: Bool
    ) async {
        let disconnection = RealtimeSessionDisconnection(reason: reason, willRetry: willRetry)
        await handleTransportEvent(
            capability: capability,
            event: .disconnected(disconnection)
        )
    }

    func emitSyntheticFailure(
        capability: Capability,
        message: String,
        details: [String: String] = [:]
    ) async {
        let payload = RealtimeErrorPayload(message: message, details: details)
        let failure = RealtimeSessionFailure(error: payload)
        await handleTransportEvent(
            capability: capability,
            event: .failure(failure)
        )
    }

    func refreshInventory(capability: Capability) async {
        let state = await sessionStateRegistry.currentState(for: capability)

        switch state.phase {
        case .connecting:
            logger.debug(
                "refresh_inventory_skip_connecting",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(state.phase.rawValue)
                ]
            )
            return

        case .disconnecting:
            logger.debug(
                "refresh_inventory_skip_disconnecting",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(state.phase.rawValue)
                ]
            )
            return

        case .connected:
            await performConnectedInventoryRefresh(capability: capability)

        case .failed, .idle, .noop:
            await restartSessionForInventory(capability: capability, phase: state.phase)
        }
    }

    private func performConnectedInventoryRefresh(capability: Capability) async {
        switch capability {
        case .llm:
            guard let entry = llmConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performLlmHandshake(
                session: session,
                snapshot: entry.snapshot
            )

        case .stt:
            guard let entry = sttConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performSttHandshake(
                session: session,
                snapshot: entry.snapshot,
                connectionEntry: entry
            )

        case .tts:
            guard let entry = ttsConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performTtsHandshake(
                session: session,
                snapshot: entry.snapshot,
                connectionEntry: entry
            )
        }
    }

    private func restartSessionForInventory(capability: Capability, phase: SessionPhase) async {
        logger.info(
            "refresh_inventory_restart",
            metadata: [
                "capability": .string(capability.rawValue),
                "phase": .string(phase.rawValue)
            ]
        )
        do {
            try await ensureSession(for: capability)
        } catch {
            logger.error(
                "refresh_inventory_restart_failed",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(phase.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

}

#if DEBUG
extension CapabilitySessionRegistry {
    func _testIsRehandshakePending(_ capability: Capability) -> Bool {
        pendingRehandshake[capability] == true
    }

    func _testHasActiveConnection(_ capability: Capability) -> Bool {
        switch capability {
        case .llm:
            return llmConnection != nil
        case .stt:
            return sttConnection != nil
        case .tts:
            return ttsConnection != nil
        }
    }

    func _testHasPendingLlmHandshakeRetryTask() -> Bool {
        llmHandshakeRetryTask != nil
    }
}

#endif

extension CapabilitySessionRegistry {
    func isCurrentEntry<Session>(
        _ entry: ConnectionEntry<Session>?,
        matching session: Session,
        snapshot: ProviderSnapshot
    ) -> Bool where Session: AnyObject & Sendable {
        guard let entry,
              let currentSession = entry.session
        else { return false }
        guard ObjectIdentifier(currentSession) == ObjectIdentifier(session) else {
            return false
        }
        return entry.snapshot == snapshot
    }
}
