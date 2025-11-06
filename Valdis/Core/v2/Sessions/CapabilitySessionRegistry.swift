import Foundation
import Logging
import XCTestDynamicOverlay

struct CapabilitySessionSelection: Equatable, Sendable {
    var llm: ProviderSnapshot?
    var stt: ProviderSnapshot?
    var tts: ProviderSnapshot?
    var history: ProviderSnapshot?

    init(
        llm: ProviderSnapshot? = nil,
        stt: ProviderSnapshot? = nil,
        tts: ProviderSnapshot? = nil,
        history: ProviderSnapshot? = nil
    ) {
        self.llm = llm
        self.stt = stt
        self.tts = tts
        self.history = history
    }

    func snapshot(for capability: Capability) -> ProviderSnapshot? {
        switch capability {
        case .llm:
            return llm
        case .stt:
            return stt
        case .tts:
            return tts
        case .history:
            return history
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

@available(*, deprecated, message: "Legacy session registry client; new pipeline consumes session state directly without this facade.")
struct CapabilitySessionRegistryClient: Sendable {
    var updateSelection: @Sendable (CapabilitySessionSelection) async throws -> Void
    var events: @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>
    var sessionEvents: @Sendable () async -> AsyncStream<SessionEvent>
    @available(*, deprecated, message: "Consumers will transition to SessionState stream; direct session access will be removed.")
    var llmSession: @Sendable () async throws -> LlmSession
    @available(*, deprecated, message: "Consumers will transition to SessionState stream; direct session access will be removed.")
    var sttSession: @Sendable () async throws -> SttSession
    @available(*, deprecated, message: "Consumers will transition to SessionState stream; direct session access will be removed.")
    var ttsSession: @Sendable () async throws -> TtsSession
    var reset: @Sendable (Capability) async -> Void
    @available(*, deprecated, message: "Legacy health checks; will be removed once SessionState covers readiness.")
    var existingLLMSession: @Sendable () async -> LlmSession?
    @available(*, deprecated, message: "Legacy health checks; will be removed once SessionState covers readiness.")
    var existingSTTSession: @Sendable () async -> SttSession?
    @available(*, deprecated, message: "Legacy health checks; will be removed once SessionState covers readiness.")
    var existingTTSSession: @Sendable () async -> TtsSession?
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
        llmSession: {
            XCTFail("CapabilitySessionRegistryClient.llmSession is unimplemented")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        },
        sttSession: {
            XCTFail("CapabilitySessionRegistryClient.sttSession is unimplemented")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        },
        ttsSession: {
            XCTFail("CapabilitySessionRegistryClient.ttsSession is unimplemented")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        },
        reset: { _ in
            XCTFail("CapabilitySessionRegistryClient.reset is unimplemented")
        },
        existingLLMSession: {
            XCTFail("CapabilitySessionRegistryClient.existingLLMSession is unimplemented")
            return nil
        },
        existingSTTSession: {
            XCTFail("CapabilitySessionRegistryClient.existingSTTSession is unimplemented")
            return nil
        },
        existingTTSSession: {
            XCTFail("CapabilitySessionRegistryClient.existingTTSSession is unimplemented")
            return nil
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
            llmSession: {
                try await registry.llmSession()
            },
            sttSession: {
                try await registry.sttSession()
            },
            ttsSession: {
                try await registry.ttsSession()
            },
            reset: { capability in
                await registry.reset(capability: capability)
            },
            existingLLMSession: {
                await registry.existingLLMSession()
            },
            existingSTTSession: {
                await registry.existingSTTSession()
            },
            existingTTSSession: {
                await registry.existingTTSSession()
            }
        )
    }
}

actor CapabilitySessionRegistry {
    private struct ConnectionEntry<Session: Sendable>: Sendable {
        var snapshot: ProviderSnapshot
        var connectionId: UUID
        var sessionTask: Task<Session, Error>
        var session: Session?
    }

    private struct HistoryConfiguration {
        var snapshot: ProviderSnapshot
        var shareWithLlm: Bool
        var isNoop: Bool
    }

    private struct HistoryConnectionPlan {
        var snapshot: ProviderSnapshot
        var connectionId: UUID
        var stateConnectionId: UUID?
        var usesSharedConnection: Bool
        var requiresConnection: Bool
    }

    private struct LeaseWaiter {
        var connectionId: UUID?
        var continuation: CheckedContinuation<Void, Never>
    }

    private struct HistoryConnectionEntry: Sendable {
        var snapshot: ProviderSnapshot
        var connectionId: UUID
        var requiresConnection: Bool
        var sessionTask: Task<HistorySession, Error>
        var session: HistorySession?
    }

    private let llmFactory: LlmCapabilityFactory
    private let sttFactory: SttCapabilityFactory
    private let ttsFactory: TtsCapabilityFactory
    private let historyFactory: HistoryCapabilityFactory
    private let policy: SessionPolicy
    private let logger: Logger

    private var selection = CapabilitySessionSelection()
    private var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]
    private let sessionStateRegistry: CapabilitySessionStateRegistry
    private var llmConnection: ConnectionEntry<LlmSession>?
    private var sttConnection: ConnectionEntry<SttSession>?
    private var ttsConnection: ConnectionEntry<TtsSession>?
    private var historyConnection: HistoryConnectionEntry?
    private var disconnectingLlmConnections: [UUID: ConnectionEntry<LlmSession>] = [:]
    private var disconnectingSttConnections: [UUID: ConnectionEntry<SttSession>] = [:]
    private var disconnectingTtsConnections: [UUID: ConnectionEntry<TtsSession>] = [:]
    private var disconnectingHistoryConnections: [UUID: HistoryConnectionEntry] = [:]
    private var historySelectionSnapshot: ProviderSnapshot?
    private var periodicProbeTasks: [Capability: Task<Void, Never>] = [:]
    private var leaseWaiters: [Capability: [LeaseWaiter]] = [:]
    private var leaseBarrierCounts: [Capability: Int] = [:]
    private var activeLeases: [Capability: [UUID: SessionLeaseToken]] = [:]

    init(
        sessionRegistry: CapabilitySessionStateRegistry = CapabilitySessionStateRegistry(),
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        historyFactory: HistoryCapabilityFactory,
        policy: SessionPolicy,
        logger: Logger = Logger(label: "CapabilitySessions")
    ) {
        self.llmFactory = llmFactory
        self.sttFactory = sttFactory
        self.ttsFactory = ttsFactory
        self.historyFactory = historyFactory
        self.policy = policy
        self.sessionStateRegistry = sessionRegistry
        self.logger = logger
    }

    deinit {
        observers.values.forEach { $0.finish() }
        observers.removeAll()
        periodicProbeTasks.values.forEach { $0.cancel() }
        periodicProbeTasks.removeAll()
    }

    func updateSelection(_ selection: CapabilitySessionSelection) async throws {
        self.selection = selection
        try await ensureSession(for: .llm)
        try await ensureSession(for: .stt)
        try await ensureSession(for: .tts)
        try await ensureSession(for: .history)
    }

    func events() -> AsyncStream<CapabilitySessionRegistryEvent> {
        AsyncStream { continuation in
            let id = UUID()
            Task { self.addObserver(id: id, continuation: continuation) }
        }
    }

    @available(*, deprecated, message: "Direct session acquisition will be removed in favour of SessionState stream.")
    func llmSession() async throws -> LlmSession {
        guard selection.llm != nil else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }
        try await ensureSession(for: .llm)
        guard let entry = llmConnection else {
            logger.error("LLM session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }
        if let session = entry.session {
            return session
        }
        return try await entry.sessionTask.value
    }

    @available(*, deprecated, message: "Direct session acquisition will be removed in favour of SessionState stream.")
    func sttSession() async throws -> SttSession {
        guard selection.stt != nil else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        try await ensureSession(for: .stt)
        guard let entry = sttConnection else {
            logger.error("STT session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        if let session = entry.session {
            return session
        }
        return try await entry.sessionTask.value
    }

    @available(*, deprecated, message: "Direct session acquisition will be removed in favour of SessionState stream.")
    func ttsSession() async throws -> TtsSession {
        guard selection.tts != nil else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        try await ensureSession(for: .tts)
        guard let entry = ttsConnection else {
            logger.error("TTS session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        if let session = entry.session {
            return session
        }
        return try await entry.sessionTask.value
    }

    func reset(capability: Capability) async {
        switch capability {
        case .llm:
            await teardownLlmConnection(reason: .explicitReset)
        case .stt:
            await teardownSttConnection(reason: .explicitReset)
        case .tts:
            await teardownTtsConnection(reason: .explicitReset)
        case .history:
            await teardownHistoryConnection(reason: .explicitReset)
        }
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingLLMSession() async -> LlmSession? {
        guard let entry = llmConnection else { return nil }
        if let session = entry.session { return session }
        return try? await entry.sessionTask.value
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingSTTSession() async -> SttSession? {
        guard let entry = sttConnection else { return nil }
        if let session = entry.session { return session }
        return try? await entry.sessionTask.value
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingTTSSession() async -> TtsSession? {
        guard let entry = ttsConnection else { return nil }
        if let session = entry.session { return session }
        return try? await entry.sessionTask.value
    }

    func withLlmSession(connectionId: UUID?, _ body: @Sendable (LlmSession) async -> Void) async {
        guard let session = await sessionForLlm(connectionId: connectionId) else { return }
        await body(session)
    }

    func withLlmLease<R>(
        connectionId: UUID?,
        _ body: @Sendable (SessionLease<LlmSession>) async throws -> R
    ) async throws -> R {
        guard let lease = await makeLlmLease(connectionId: connectionId) else {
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

    func withHistorySession(connectionId: UUID?, _ body: @Sendable (HistorySession) async -> Void) async {
        guard let session = await sessionForHistory(connectionId: connectionId) else { return }
        await body(session)
    }
}

// MARK: - History (жесть)

extension CapabilitySessionRegistry {
    // Всё, что ниже — особый ад для history,
    // потому что она живёт на LLM и прикидывается отдельной капабилой.

    func ensureHistoryConnection(_ selectionSnapshot: ProviderSnapshot?) async {
        guard let configuration = resolveHistoryConfiguration(selectionSnapshot: selectionSnapshot) else {
            await teardownHistoryConnection(reason: .selectionChanged)
            return
        }

        let plan = makeHistoryConnectionPlan(configuration: configuration)

        if var current = historyConnection, current.snapshot == plan.snapshot {
            if current.connectionId != plan.connectionId {
                await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                await startHistoryConnection(plan: plan)
                return
            }

            if current.requiresConnection != plan.requiresConnection {
                await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
                await startHistoryConnection(plan: plan)
                return
            }

            if current.snapshot != plan.snapshot {
                current.snapshot = plan.snapshot
                historyConnection = current
            }

            publishHistoryProviderChanged(plan.snapshot)

            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = plan.stateConnectionId
                if plan.requiresConnection == false {
                    state.phase = .connected
                }
                state.failure = nil
            }
            return
        }

        if historyConnection != nil {
            await teardownHistoryConnection(reason: .selectionChanged, transitioningToNewProvider: true)
        }

        await startHistoryConnection(plan: plan)
    }

    func teardownHistoryConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard var entry = historyConnection else {
            if transitioningToNewProvider == false, historySelectionSnapshot != nil {
                publishHistoryProviderChanged(nil)
                await updateState(for: .history) { state in
                    state.connectionId = nil
                    state.provider = nil
                    state.phase = .idle
                    state.failure = nil
                }
            }
            return
        }

        historyConnection = nil
        let connectionId = entry.connectionId
        let requiresConnection = entry.requiresConnection
        let shouldAwaitHooks = requiresConnection && reason != .networkLost

        if shouldAwaitHooks {
            disconnectingHistoryConnections[connectionId] = entry
        }

        if requiresConnection {
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.phase = .disconnecting
                    state.failure = nil
                }
            }
        }

        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: .history,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingHistoryConnections.removeValue(forKey: connectionId)
        } else if requiresConnection {
            await sessionStateRegistry.clearDisconnectHooks(capability: .history, connectionId: connectionId)
        }

        if requiresConnection {
            publish(.willDisconnect(
                capability: .history,
                provider: entry.snapshot,
                reason: reason
            ))
        }

        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }

        if transitioningToNewProvider == false {
            publishHistoryProviderChanged(nil)
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.connectionId = nil
                }
                state.phase = .idle
                state.provider = nil
                state.failure = nil
            }
        } else if requiresConnection {
            await updateState(for: .history) { state in
                if state.connectionId == connectionId {
                    state.connectionId = nil
                }
            }
        }
    }

    private func resolveHistoryConfiguration(selectionSnapshot: ProviderSnapshot?) -> HistoryConfiguration? {
        if let snapshot = selectionSnapshot {
            let normalized = normalizeHistorySnapshot(snapshot)
            return HistoryConfiguration(
                snapshot: normalized,
                shareWithLlm: shouldShareHistoryWithLlm(snapshot: normalized),
                isNoop: normalized.requiresConnection == false
            )
        }

        guard let llmSnapshot = selection.llm else { return nil }
        guard llmSnapshot.requiresRealtime else { return nil }
        return HistoryConfiguration(
            snapshot: deriveHistorySnapshot(from: llmSnapshot),
            shareWithLlm: true,
            isNoop: llmSnapshot.requiresRealtime == false
        )
    }

    private func makeHistoryConnectionPlan(configuration: HistoryConfiguration) -> HistoryConnectionPlan {
        var usesSharedConnection = false
        var connectionId: UUID

        let requiresConnection = configuration.isNoop ? false : configuration.snapshot.requiresConnection

        if requiresConnection {
            if configuration.shareWithLlm, let llmConnection {
                connectionId = llmConnection.connectionId
                usesSharedConnection = true
            } else if let current = historyConnection, current.snapshot == configuration.snapshot {
                connectionId = current.connectionId
            } else {
                connectionId = UUID()
            }
        } else if let current = historyConnection, current.snapshot == configuration.snapshot {
            connectionId = current.connectionId
        } else {
            connectionId = UUID()
        }

        let stateConnectionId = requiresConnection ? connectionId : nil

        return HistoryConnectionPlan(
            snapshot: configuration.snapshot,
            connectionId: connectionId,
            stateConnectionId: stateConnectionId,
            usesSharedConnection: usesSharedConnection,
            requiresConnection: requiresConnection
        )
    }

    private func startHistoryConnection(plan: HistoryConnectionPlan) async {
        publishHistoryProviderChanged(plan.snapshot)

        guard plan.requiresConnection else {
            historyConnection = nil
            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = nil
                state.phase = .noop
                state.failure = nil
            }
            return
        }

        await updateState(for: .history) { state in
            state.provider = plan.snapshot
            state.connectionId = plan.stateConnectionId
            state.phase = .connecting
            state.failure = nil
        }

        let historyFactory = self.historyFactory
        let task = Task<HistorySession, Error> {
            try await historyFactory.make(plan.snapshot)
        }

        historyConnection = HistoryConnectionEntry(
            snapshot: plan.snapshot,
            connectionId: plan.connectionId,
            requiresConnection: plan.requiresConnection,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                let mode: HistorySession.Mode = {
                    if plan.requiresConnection {
                        return plan.usesSharedConnection ? .sharedWithLlm : .dedicated
                    }
                    return .noop
                }()
                let configuredSession = session.withMode(mode)
                await self.finishHistoryConnectionSuccess(
                    connectionId: plan.connectionId,
                    plan: plan,
                    session: configuredSession
                )
            } catch {
                await self.finishHistoryConnectionFailure(
                    connectionId: plan.connectionId,
                    snapshot: plan.snapshot,
                    error: error
                )
            }
        }
    }

    private func finishHistoryConnectionSuccess(
        connectionId: UUID,
        plan: HistoryConnectionPlan,
        session: HistorySession
    ) async {
        guard var entry = historyConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        historyConnection = entry

        if plan.requiresConnection {
            await markConnectionReady(capability: .history, connectionId: connectionId)
        } else {
            await updateState(for: .history) { state in
                state.provider = plan.snapshot
                state.connectionId = plan.stateConnectionId
                state.phase = .connected
                state.failure = nil
            }
        }
    }

    private func finishHistoryConnectionFailure(
        connectionId: UUID,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard let entry = historyConnection, entry.connectionId == connectionId else { return }
        historyConnection = nil

        await updateState(for: .history) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }

        publishHistoryProviderChanged(nil)

        logger.error("Failed to start History session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }
}

private extension CapabilitySessionRegistry {
    func hasActiveLease(capability: Capability, connectionId: UUID?) -> Bool {
        guard let tokens = activeLeases[capability] else { return false }
        if let connectionId {
            return tokens.values.contains { $0.connectionId == connectionId }
        }
        return tokens.isEmpty == false
    }

    func notifyLeaseWaiters(for capability: Capability) {
        guard var waiters = leaseWaiters[capability], waiters.isEmpty == false else { return }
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

    func sessionEvents() async -> AsyncStream<SessionEvent> {
        await sessionStateRegistry.observe()
    }

    func removeObserver(id: UUID) {
        observers.removeValue(forKey: id)
    }

    func publish(_ event: CapabilitySessionRegistryEvent) {
        for continuation in observers.values {
            continuation.yield(event)
        }
    }

    private func legacyDescriptor(from snapshot: ProviderSnapshot) -> ProviderDescriptor {
        ProviderDescriptor(
            id: snapshot.id,
            kind: snapshot.kind,
            baseURL: snapshot.baseURL,
            keychainRef: snapshot.keychainRef,
            credentials: nil,
            authKind: snapshot.authKind
        )
    }

    private func normalizeHistorySnapshot(_ snapshot: ProviderSnapshot) -> ProviderSnapshot {
        guard snapshot.capability != .history else { return snapshot }
        return ProviderSnapshot(
            id: snapshot.id,
            capability: .history,
            kind: snapshot.kind,
            label: snapshot.label,
            baseURL: snapshot.baseURL,
            authKind: snapshot.authKind,
            keychainRef: snapshot.keychainRef,
            updatedAt: snapshot.updatedAt
        )
    }

    private func deriveHistorySnapshot(from llmSnapshot: ProviderSnapshot) -> ProviderSnapshot {
        ProviderSnapshot(
            id: llmSnapshot.id,
            capability: .history,
            kind: llmSnapshot.kind,
            label: llmSnapshot.label,
            baseURL: llmSnapshot.baseURL,
            authKind: llmSnapshot.authKind,
            keychainRef: llmSnapshot.keychainRef,
            updatedAt: llmSnapshot.updatedAt
        )
    }

    private func shouldShareHistoryWithLlm(snapshot: ProviderSnapshot) -> Bool {
        guard snapshot.requiresConnection else { return false }
        guard let llmSnapshot = selection.llm else { return false }
        guard llmSnapshot.requiresRealtime else { return false }
        return llmSnapshot.id == snapshot.id
    }

    private func publishHistoryProviderChanged(_ snapshot: ProviderSnapshot?) {
        if historySelectionSnapshot != snapshot {
            historySelectionSnapshot = snapshot
            publish(.activeProviderChanged(capability: .history, provider: snapshot))
        } else {
            historySelectionSnapshot = snapshot
        }
    }

    func sessionForLlm(connectionId: UUID?) async -> LlmSession? {
        if let connectionId {
            if let entry = disconnectingLlmConnections[connectionId] {
                return await resolveSession(from: entry)
            }
            guard let entry = llmConnection, entry.connectionId == connectionId else { return nil }
            return await resolveSession(from: entry)
        }
        guard let entry = llmConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func sessionForStt(connectionId: UUID?) async -> SttSession? {
        if let connectionId {
            if let entry = disconnectingSttConnections[connectionId] {
                return await resolveSession(from: entry)
            }
            guard let entry = sttConnection, entry.connectionId == connectionId else { return nil }
            return await resolveSession(from: entry)
        }
        guard let entry = sttConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func sessionForTts(connectionId: UUID?) async -> TtsSession? {
        if let connectionId {
            if let entry = disconnectingTtsConnections[connectionId] {
                return await resolveSession(from: entry)
            }
            guard let entry = ttsConnection, entry.connectionId == connectionId else { return nil }
            return await resolveSession(from: entry)
        }
        guard let entry = ttsConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func sessionForHistory(connectionId: UUID?) async -> HistorySession? {
        if let connectionId {
            if let entry = disconnectingHistoryConnections[connectionId] {
                return await resolveHistorySession(from: entry)
            }
            if let entry = historyConnection, entry.connectionId == connectionId {
                return await resolveHistorySession(from: entry)
            }
            return nil
        }

        if let entry = historyConnection {
            return await resolveHistorySession(from: entry)
        }

        return nil
    }

    private func makeLlmLease(connectionId: UUID?) async -> SessionLease<LlmSession>? {
        if leaseBarrierCounts[.llm] != nil {
            return nil
        }
        let entry: ConnectionEntry<LlmSession>?
        if let connectionId {
            if let disconnecting = disconnectingLlmConnections[connectionId] {
                entry = disconnecting
            } else if let current = llmConnection, current.connectionId == connectionId {
                entry = current
            } else {
                entry = nil
            }
        } else {
            entry = llmConnection
        }

        guard let entry else { return nil }
        guard let session = await resolveSession(from: entry) else { return nil }

        var state = await sessionStateRegistry.currentState(for: .llm)
        state.connectionId = entry.connectionId
        state.provider = entry.snapshot

        let token = SessionLeaseToken(
            capability: .llm,
            connectionId: entry.connectionId
        )
        registerLease(token)
        return SessionLease(session: session, state: state, token: token)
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
        guard capability != .history else { return }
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
               let session = await sessionForLlm(connectionId: entry.connectionId) {
                do {
                    try await session.listModels(LlmModelListRequest(requestID: UUID()))
                } catch {
                    await handleLlmPeriodicProbeFailure(
                        connectionId: entry.connectionId,
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
                    )
                }
            } else {
                try? await ensureSession(for: .llm)
            }

        case .stt:
            guard selection.stt != nil else {
                cancelPeriodicProbe(for: .stt)
                return
            }
            if let entry = sttConnection,
               let session = await sessionForStt(connectionId: entry.connectionId) {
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
               let session = await sessionForTts(connectionId: entry.connectionId) {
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
                try? await ensureSession(for: .tts)
            }

        case .history:
            return
        }
    }

    @available(*, deprecated, message: "Legacy selection ensure. Will be replaced by ConnectionEntry orchestration.")
    func ensureSession(for capability: Capability) async throws {
        switch capability {
        case .llm:
            try await ensureLlmConnection(snapshot: selection.llm)
        case .stt:
            try await ensureSttConnection(snapshot: selection.stt)
        case .tts:
            try await ensureTtsConnection(snapshot: selection.tts)
        case .history:
            await ensureHistoryConnection(selection.history)
        }
    }

    func ensureLlmConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            let descriptor = legacyDescriptor(from: snapshot)
            if var current = llmConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    let connectionId = current.connectionId
                    current.snapshot = snapshot
                    llmConnection = current
                    await updateState(for: .llm) { state in
                        guard state.connectionId == connectionId else { return }
                        state.provider = snapshot
                    }
                }
                return
            }
            await teardownLlmConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startLlmConnection(snapshot: snapshot, descriptor: descriptor)
        } else {
            await teardownLlmConnection(reason: .selectionChanged)
        }
    }

    func ensureSttConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            let descriptor = legacyDescriptor(from: snapshot)
            if var current = sttConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    let connectionId = current.connectionId
                    current.snapshot = snapshot
                    sttConnection = current
                    await updateState(for: .stt) { state in
                        guard state.connectionId == connectionId else { return }
                        state.provider = snapshot
                    }
                }
                return
            }
            await teardownSttConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startSttConnection(snapshot: snapshot, descriptor: descriptor)
        } else {
            await teardownSttConnection(reason: .selectionChanged)
        }
    }

    func ensureTtsConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            let descriptor = legacyDescriptor(from: snapshot)
            if var current = ttsConnection, current.snapshot == snapshot {
                if current.snapshot != snapshot {
                    let connectionId = current.connectionId
                    current.snapshot = snapshot
                    ttsConnection = current
                    await updateState(for: .tts) { state in
                        guard state.connectionId == connectionId else { return }
                        state.provider = snapshot
                    }
                }
                return
            }
            logger.debug("Starting TTS connection", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "kind": .string(snapshot.kind.rawValue),
                "baseURL": .string(snapshot.baseURL)
            ])
            await teardownTtsConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startTtsConnection(snapshot: snapshot, descriptor: descriptor)
        } else {
            await teardownTtsConnection(reason: .selectionChanged)
        }
    }

    func startLlmConnection(snapshot: ProviderSnapshot, descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeProviderChanged(capability: .llm, provider: snapshot))
        await updateState(for: .llm) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let llmFactory = self.llmFactory
        let policy = self.policy
        let task = Task<LlmSession, Error> {
            let capability = try await llmFactory.make(descriptor)
            return LlmSession(
                descriptor: descriptor,
                capability: capability,
                policy: policy
            )
        }

        llmConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.finishLlmConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishLlmConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    func startSttConnection(snapshot: ProviderSnapshot, descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeProviderChanged(capability: .stt, provider: snapshot))
        await updateState(for: .stt) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let sttFactory = self.sttFactory
        let policy = self.policy
        let task = Task<SttSession, Error> {
            let capability = try await sttFactory.make(descriptor)
            return SttSession(
                descriptor: descriptor,
                capability: capability,
                policy: policy
            )
        }

        sttConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                await self.finishSttConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishSttConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    private func resolveSession<Session>(from entry: ConnectionEntry<Session>) async -> Session? {
        if let session = entry.session {
            return session
        }
        return try? await entry.sessionTask.value
    }

    private func resolveHistorySession(from entry: HistoryConnectionEntry) async -> HistorySession? {
        if let session = entry.session {
            return session
        }
        return try? await entry.sessionTask.value
    }

    func startTtsConnection(snapshot: ProviderSnapshot, descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeProviderChanged(capability: .tts, provider: snapshot))
        await updateState(for: .tts) { state in
            state.connectionId = connectionId
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let ttsFactory = self.ttsFactory
        let policy = self.policy
        let task = Task<TtsSession, Error> {
            let capability = try await ttsFactory.make(descriptor)
            return TtsSession(
                descriptor: descriptor,
                capability: capability,
                policy: policy
            )
        }

        ttsConnection = ConnectionEntry(
            snapshot: snapshot,
            connectionId: connectionId,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                logger.debug("TTS session created", metadata: [
                    "provider": .string(snapshot.id.uuidString),
                    "connection": .string(connectionId.uuidString)
                ])
                await self.finishTtsConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                logger.warning("TTS session failed", metadata: [
                    "provider": .string(snapshot.id.uuidString),
                    "connection": .string(connectionId.uuidString),
                    "error": .string(String(describing: error))
                ])
                await self.finishTtsConnectionFailure(connectionId: connectionId, snapshot: snapshot, error: error)
            }
        }
    }

    func performLlmHandshake(connectionId: UUID, session: LlmSession, snapshot: ProviderSnapshot) async {
        do {
            try await session.listModels(LlmModelListRequest(requestID: UUID()))
            guard let current = llmConnection, current.connectionId == connectionId else { return }
            await markConnectionReady(capability: .llm, connectionId: connectionId)
        } catch {
            await handleLlmHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func performSttHandshake(connectionId: UUID, session: SttSession, snapshot: ProviderSnapshot) async {
        do {
            try await session.listModels(SttModelListRequest(requestID: UUID()))
            guard let current = sttConnection, current.connectionId == connectionId else { return }
            await markConnectionReady(capability: .stt, connectionId: connectionId)
        } catch {
            await handleSttHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func performTtsHandshake(connectionId: UUID, session: TtsSession, snapshot: ProviderSnapshot) async {
        do {
            let requestID = UUID()
            logger.debug("TTS handshake listModels", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString),
                "requestID": .string(requestID.uuidString)
            ])
            try await session.listModels(TtsModelListRequest(requestID: requestID))
            guard let current = ttsConnection, current.connectionId == connectionId else { return }
            logger.debug("TTS handshake succeeded", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString)
            ])
            await markConnectionReady(capability: .tts, connectionId: connectionId)
        } catch {
            logger.warning("TTS handshake failed", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "connection": .string(connectionId.uuidString),
                "error": .string(String(describing: error))
            ])
            await handleTtsHandshakeFailure(connectionId: connectionId, session: session, snapshot: snapshot, error: error)
        }
    }

    func handleLlmPeriodicProbeFailure(
        connectionId: UUID,
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("LLM periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleLlmHandshakeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: error
        )

        try? await ensureSession(for: .llm)
    }

    func handleSttPeriodicProbeFailure(
        connectionId: UUID,
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("STT periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleSttHandshakeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: error
        )

        try? await ensureSession(for: .stt)
    }

    func handleTtsPeriodicProbeFailure(
        connectionId: UUID,
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        logger.warning("TTS periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleTtsHandshakeFailure(
            connectionId: connectionId,
            session: session,
            snapshot: snapshot,
            error: error
        )

        try? await ensureSession(for: .tts)
    }

    func finishLlmConnectionSuccess(connectionId: UUID, session: LlmSession) async {
        guard var entry = llmConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        llmConnection = entry
        await performLlmHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishSttConnectionSuccess(connectionId: UUID, session: SttSession) async {
        guard var entry = sttConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        sttConnection = entry
        await performSttHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishTtsConnectionSuccess(connectionId: UUID, session: TtsSession) async {
        guard var entry = ttsConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        ttsConnection = entry
        await performTtsHandshake(connectionId: connectionId, session: session, snapshot: entry.snapshot)
    }

    func finishLlmConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard llmConnection?.connectionId == connectionId else { return }
        llmConnection = nil
        await updateState(for: .llm) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .llm, immediate: false)

        logger.error("Failed to start LLM session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func finishSttConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard sttConnection?.connectionId == connectionId else { return }
        sttConnection = nil
        await updateState(for: .stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .stt, immediate: false)

        logger.error("Failed to start STT session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func finishTtsConnectionFailure(connectionId: UUID, snapshot: ProviderSnapshot, error: Error) async {
        guard ttsConnection?.connectionId == connectionId else { return }
        ttsConnection = nil
        await updateState(for: .tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .tts, immediate: false)

        logger.error("Failed to start TTS session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleLlmHandshakeFailure(
        connectionId: UUID,
        session: LlmSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard llmConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }
        llmConnection = nil
        await session.teardown()
        await updateState(for: .llm) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .llm, immediate: false)
        logger.error("Failed to establish LLM session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleSttHandshakeFailure(
        connectionId: UUID,
        session: SttSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard sttConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }
        sttConnection = nil
        await session.teardown()
        await updateState(for: .stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .stt, immediate: false)
        logger.error("Failed to establish STT session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleTtsHandshakeFailure(
        connectionId: UUID,
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error
    ) async {
        guard ttsConnection?.connectionId == connectionId else {
            await session.teardown()
            return
        }
        ttsConnection = nil
        await session.teardown()
        await updateState(for: .tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: error.localizedDescription,
                occurredAt: .now
            )
        }
        await schedulePeriodicProbe(for: .tts, immediate: false)
        logger.error("Failed to establish TTS session handshake", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func teardownLlmConnection(reason: SessionDisconnectReason, transitioningToNewProvider: Bool = false) async {
        guard let entry = llmConnection else { return }
        await awaitLeaseBarrier(capability: .llm, connectionId: entry.connectionId)
        if let historyEntry = historyConnection, historyEntry.connectionId == entry.connectionId {
            await teardownHistoryConnection(reason: reason, transitioningToNewProvider: transitioningToNewProvider)
        }
        llmConnection = nil
        let connectionId = entry.connectionId
        let shouldAwaitHooks = reason != .networkLost
        if shouldAwaitHooks {
            disconnectingLlmConnections[connectionId] = entry
        }
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .llm, immediate: false)
        } else if transitioningToNewProvider == false {
            cancelPeriodicProbe(for: .llm)
        }
        await updateState(for: .llm) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: .llm,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingLlmConnections.removeValue(forKey: connectionId)
        } else {
            await sessionStateRegistry.clearDisconnectHooks(capability: .llm, connectionId: connectionId)
        }
        publish(.willDisconnect(
            capability: .llm,
            provider: entry.snapshot,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewProvider == false {
            await updateState(for: .llm) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeProviderChanged(capability: .llm, provider: nil))
        }
    }

    func teardownSttConnection(reason: SessionDisconnectReason, transitioningToNewProvider: Bool = false) async {
        guard let entry = sttConnection else { return }
        await awaitLeaseBarrier(capability: .stt, connectionId: entry.connectionId)
        sttConnection = nil
        let connectionId = entry.connectionId
        let shouldAwaitHooks = reason != .networkLost
        if shouldAwaitHooks {
            disconnectingSttConnections[connectionId] = entry
        }
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .stt, immediate: false)
        } else if transitioningToNewProvider == false {
            cancelPeriodicProbe(for: .stt)
        }
        await updateState(for: .stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: .stt,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingSttConnections.removeValue(forKey: connectionId)
        } else {
            await sessionStateRegistry.clearDisconnectHooks(capability: .stt, connectionId: connectionId)
        }
        publish(.willDisconnect(
            capability: .stt,
            provider: entry.snapshot,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewProvider == false {
            await updateState(for: .stt) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeProviderChanged(capability: .stt, provider: nil))
        }
    }

    func teardownTtsConnection(reason: SessionDisconnectReason, transitioningToNewProvider: Bool = false) async {
        guard let entry = ttsConnection else { return }
        await awaitLeaseBarrier(capability: .tts, connectionId: entry.connectionId)
        ttsConnection = nil
        let connectionId = entry.connectionId
        let shouldAwaitHooks = reason != .networkLost
        if shouldAwaitHooks {
            disconnectingTtsConnections[connectionId] = entry
        }
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .tts, immediate: false)
        } else if transitioningToNewProvider == false {
            cancelPeriodicProbe(for: .tts)
        }
        await updateState(for: .tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        if shouldAwaitHooks {
            await sessionStateRegistry.runBeforeDisconnectHooks(
                capability: .tts,
                connectionId: connectionId,
                reason: reason
            )
            disconnectingTtsConnections.removeValue(forKey: connectionId)
        } else {
            await sessionStateRegistry.clearDisconnectHooks(capability: .tts, connectionId: connectionId)
        }
        publish(.willDisconnect(
            capability: .tts,
            provider: entry.snapshot,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewProvider == false {
            await updateState(for: .tts) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeProviderChanged(capability: .tts, provider: nil))
        }
    }

    @discardableResult
    func updateState(for capability: Capability, _ mutation: @Sendable (inout SessionState) -> Void) async -> SessionState {
        await sessionStateRegistry.updateState(for: capability, mutation: mutation)
    }

}
