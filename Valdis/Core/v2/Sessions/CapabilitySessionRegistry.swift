import Foundation
import Logging
import XCTestDynamicOverlay

struct CapabilitySessionSelection: Equatable, Sendable {
    var llm: ProviderSnapshot?
    var stt: ProviderSnapshot?
    var tts: ProviderSnapshot?

    init(
        llm: ProviderSnapshot? = nil,
        stt: ProviderSnapshot? = nil,
        tts: ProviderSnapshot? = nil
    ) {
        self.llm = llm
        self.stt = stt
        self.tts = tts
    }

    func snapshot(for capability: Capability) -> ProviderSnapshot? {
        switch capability {
        case .llm:
            return llm
        case .stt:
            return stt
        case .tts:
            return tts
        }
    }
}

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
    var updateSelection: @Sendable (CapabilitySessionSelection) async throws -> Void
    var events: @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>
    var sessionEvents: @Sendable () async -> AsyncStream<SessionEvent>
    var reset: @Sendable (Capability) async -> Void
}

extension CapabilitySessionRegistryClient {
    static let unimplemented = Self(
        updateSelection: { _ in
            XCTFail("CapabilitySessionRegistryClient.updateSelection is unimplemented")
        },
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
            updateSelection: { selection in
                try await registry.updateSelection(selection)
            },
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
        var snapshot: ProviderSnapshot
        var connectionId: UUID
        var sessionTask: Task<Session, Error>
        var session: Session?
    }

    struct LeaseWaiter {
        var connectionId: UUID?
        var continuation: CheckedContinuation<Void, Never>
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

    var selection = CapabilitySessionSelection()
    var selectionRecords: [Capability: RoleSelectionRecord?] = [:]
    var providerInventories: [Capability: [ProviderSnapshot]] = [:]
    var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]
    let sessionStateRegistry: CapabilitySessionStateRegistry
    var llmConnection: ConnectionEntry<LlmSession>?
    var sttConnection: ConnectionEntry<SttSession>?
    var ttsConnection: ConnectionEntry<TtsSession>?
    var disconnectingLlmConnection: ConnectionEntry<LlmSession>? = nil
    var disconnectingSttConnections: [UUID: ConnectionEntry<SttSession>] = [:]
    var disconnectingTtsConnections: [UUID: ConnectionEntry<TtsSession>] = [:]
    var transportMonitorTasks: [Capability: Task<Void, Never>] = [:]
    var pendingLlmRehandshakeConnectionId: UUID? = nil
    var periodicProbeTasks: [Capability: Task<Void, Never>] = [:]
    var leaseWaiters: [Capability: [LeaseWaiter]] = [:]
    var leaseBarrierCounts: [Capability: Int] = [:]
    var activeLeases: [Capability: [UUID: SessionLeaseToken]] = [:]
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

    func updateSelection(_ selection: CapabilitySessionSelection) async throws {
        self.selection = selection
        selectionRecords[.llm] = makeSelectionRecord(from: selection.llm, capability: .llm)
        selectionRecords[.stt] = makeSelectionRecord(from: selection.stt, capability: .stt)
        selectionRecords[.tts] = makeSelectionRecord(from: selection.tts, capability: .tts)
        try await ensureSession(for: .llm)
        try await ensureSession(for: .stt)
        try await ensureSession(for: .tts)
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
        switch capability {
        case .llm:
            selection.llm = provider
        case .stt:
            selection.stt = provider
        case .tts:
            selection.tts = provider
        }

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

    func withLlmSession(_ body: @Sendable (LlmSession) async -> Void) async {
        guard let session = await sessionForLlm() else { return }
        await body(session)
    }

    func withLlmLease<R>(
        _ body: @Sendable (SessionLease<LlmSession>) async throws -> R
    ) async throws -> R {
        guard let lease = await makeLlmLease() else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }

        do {
            let result = try await body(lease)
            removeLease(lease.token)
            return result
        } catch {
            removeLease(lease.token)
            throw error
        }
    }

    func withSttSession(connectionId: UUID?, _ body: @Sendable (SttSession) async -> Void) async {
        guard let session = await sessionForStt(connectionId: connectionId) else { return }
        await body(session)
    }

    func withTtsSession(connectionId: UUID?, _ body: @Sendable (TtsSession) async -> Void) async {
        guard let session = await sessionForTts(connectionId: connectionId) else { return }
        await body(session)
    }

    func withHistorySession(_ body: @Sendable (HistorySession) async -> Void) async {
        guard let session = await sessionForHistory() else { return }
        await body(session)
    }
}

extension CapabilitySessionRegistry {
    func hasActiveLease(capability: Capability, connectionId: UUID?) -> Bool {
        guard let tokens = activeLeases[capability] else { return false }
        if let connectionId {
            return tokens.values.contains { $0.connectionId == connectionId }
        }
        return tokens.isEmpty == false
    }

    func notifyLeaseWaiters(for capability: Capability) {
        guard let waiters = leaseWaiters[capability], waiters.isEmpty == false else { return }
        var remaining: [LeaseWaiter] = []
        for waiter in waiters {
            if hasActiveLease(capability: capability, connectionId: waiter.connectionId) == false {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        if remaining.isEmpty {
            leaseWaiters.removeValue(forKey: capability)
        } else {
            leaseWaiters[capability] = remaining
        }
    }

    func incrementLeaseBarrier(for capability: Capability) {
        leaseBarrierCounts[capability, default: 0] += 1
    }

    func decrementLeaseBarrier(for capability: Capability) {
        guard let current = leaseBarrierCounts[capability] else { return }
        if current <= 1 {
            leaseBarrierCounts.removeValue(forKey: capability)
        } else {
            leaseBarrierCounts[capability] = current - 1
        }
    }

    func registerLease(_ token: SessionLeaseToken) {
        var capabilityLeases = activeLeases[token.capability] ?? [:]
        capabilityLeases[token.leaseId] = token
        activeLeases[token.capability] = capabilityLeases
    }

    func removeLease(_ token: SessionLeaseToken) {
        guard var capabilityLeases = activeLeases[token.capability] else { return }
        capabilityLeases.removeValue(forKey: token.leaseId)
        if capabilityLeases.isEmpty {
            activeLeases.removeValue(forKey: token.capability)
        } else {
            activeLeases[token.capability] = capabilityLeases
        }
        notifyLeaseWaiters(for: token.capability)
    }

    func awaitLeaseBarrier(capability: Capability, connectionId: UUID?) async {
        incrementLeaseBarrier(for: capability)
        defer { decrementLeaseBarrier(for: capability) }

        guard hasActiveLease(capability: capability, connectionId: connectionId) else {
            return
        }

        await withCheckedContinuation { continuation in
            let waiter = LeaseWaiter(connectionId: connectionId, continuation: continuation)
            var waiters = leaseWaiters[capability] ?? []
            waiters.append(waiter)
            leaseWaiters[capability] = waiters
        }
    }

    func addObserver(
        id: UUID,
        continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    ) {
        continuation.onTermination = { @Sendable _ in
            Task { await self.removeObserver(id: id) }
        }

        observers[id] = continuation

        for capability in Capability.allCases {
            let provider = selection.snapshot(for: capability)
            continuation.yield(.activeProviderChanged(capability: capability, provider: provider))
        }
    }

    func contextualConnectionId(for capability: Capability) -> UUID? {
        guard let context = CapabilitySessionDisconnectContext.current else { return nil }
        guard context.token.capability == capability else { return nil }
        return context.token.connectionId
    }

    func sessionEvents() async -> AsyncStream<SessionEvent> {
        await sessionStateRegistry.observe()
    }

    func removeObserver(id: UUID) {
        observers.removeValue(forKey: id)
    }

    func markConnectionReady(capability: Capability, connectionId: UUID) async {
        await updateState(for: capability) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .connected
            state.failure = nil
        }
        await schedulePeriodicProbe(for: capability, immediate: false)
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
            guard selection.llm != nil else {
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
                        connectionId: entry.connectionId,
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
                    )
                }
            } else {
                _ = try? await ensureSession(for: .llm)
            }

        case .stt:
            guard selection.stt != nil else {
                cancelPeriodicProbe(for: .stt)
                return
            }
            if let entry = sttConnection,
                let session = await sessionForStt(connectionId: entry.connectionId)
            {
                do {
                    try await session.listModels(SttModelListRequest(requestID: UUID()))
                } catch {
                    await handleSttPeriodicProbeFailure(
                        connectionId: entry.connectionId,
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
                    )
                }
            } else {
                try? await ensureSession(for: .stt)
            }

        case .tts:
            guard selection.tts != nil else {
                cancelPeriodicProbe(for: .tts)
                return
            }
            if let entry = ttsConnection,
                let session = await sessionForTts(connectionId: entry.connectionId)
            {
                do {
                    try await session.listModels(TtsModelListRequest(requestID: UUID()))
                } catch {
                    await handleTtsPeriodicProbeFailure(
                        connectionId: entry.connectionId,
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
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
            try await ensureLlmConnection(snapshot: selection.llm)
        case .stt:
            try await ensureSttConnection(snapshot: selection.stt)
        case .tts:
            try await ensureTtsConnection(snapshot: selection.tts)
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

    private func makeSelectionRecord(from snapshot: ProviderSnapshot?, capability: Capability) -> RoleSelectionRecord? {
        guard let snapshot else { return nil }
        return RoleSelectionRecord(
            capability: capability,
            instanceId: snapshot.id,
            resourceID: "",
            paramsJSON: Data(),
            updatedAt: Date()
        )
    }

    func resolveSession<Session>(from entry: ConnectionEntry<Session>) async -> Session? {
        if let session = entry.session {
            return session
        }
        return try? await entry.sessionTask.value
    }

    @discardableResult
    func updateState(for capability: Capability, _ mutation: @Sendable (inout SessionState) -> Void) async
        -> SessionState
    {
        await sessionStateRegistry.updateState(for: capability, mutation: mutation)
    }

    func startTransportObserver(
        capability: Capability,
        connectionId: UUID,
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
                    connectionId: connectionId,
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
        connectionId: UUID,
        event: RealtimeSessionEvent
    ) async {
        if case .message = event {
            return
        }

        await updateState(for: capability) { state in
            guard state.connectionId == connectionId else { return }
            switch event {
            case .connected:
                state.phase = .connected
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
               pendingLlmRehandshakeConnectionId == connectionId {
                pendingLlmRehandshakeConnectionId = nil
                shouldRehandshake = true
            }
        case .disconnected:
            if capability == .llm {
                pendingLlmRehandshakeConnectionId = connectionId
            }
        case .failure:
            if capability == .llm {
                pendingLlmRehandshakeConnectionId = connectionId
            }
        case .message:
            break
        }

        if shouldRehandshake {
            await rehandshakeLlmConnection(connectionId: connectionId)
        }
    }

    func emitSyntheticDisconnection(
        capability: Capability,
        connectionId: UUID,
        reason: String?,
        willRetry: Bool
    ) async {
        let disconnection = RealtimeSessionDisconnection(reason: reason, willRetry: willRetry)
        await handleTransportEvent(
            capability: capability,
            connectionId: connectionId,
            event: .disconnected(disconnection)
        )
    }

    func emitSyntheticFailure(
        capability: Capability,
        connectionId: UUID,
        message: String,
        details: [String: String] = [:]
    ) async {
        let payload = RealtimeErrorPayload(message: message, details: details)
        let failure = RealtimeSessionFailure(error: payload)
        await handleTransportEvent(
            capability: capability,
            connectionId: connectionId,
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
                connectionId: entry.connectionId,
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
                connectionId: entry.connectionId,
                session: session,
                snapshot: entry.snapshot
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
                connectionId: entry.connectionId,
                session: session,
                snapshot: entry.snapshot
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
