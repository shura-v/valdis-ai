import Foundation
import Logging
import XCTestDynamicOverlay

@available(*, deprecated, message: "Legacy descriptor-based selection. Will be replaced by ConnectionEntry-driven selection state.")
struct CapabilitySessionSelection: Equatable, Sendable {
    var llm: ProviderDescriptor? // TODO: remove after ProviderDescriptor migration
    var stt: ProviderDescriptor? // TODO: remove after ProviderDescriptor migration
    var tts: ProviderDescriptor? // TODO: remove after ProviderDescriptor migration

    init(
        llm: ProviderDescriptor? = nil,
        stt: ProviderDescriptor? = nil,
        tts: ProviderDescriptor? = nil
    ) {
        self.llm = llm
        self.stt = stt
        self.tts = tts
    }

    @available(*, deprecated, message: "Legacy descriptor lookup; selection will expose connection identifiers instead.")
    func descriptor(for capability: Capability) -> ProviderDescriptor? {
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

@available(*, deprecated, message: "Will be replaced by SessionState-based events emitted from ConnectionEntry.")
enum CapabilitySessionRegistryEvent: Equatable, Sendable {
    case activeDescriptorChanged(capability: Capability, descriptor: ProviderDescriptor?) // TODO: replace with ProviderSnapshot/SessionState event
    case willDisconnect( // TODO: switch to connectionId-based event
        capability: Capability,
        descriptor: ProviderDescriptor, // TODO: drop descriptor once snapshots in place
        reason: SessionDisconnectReason
    )
}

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
        var descriptor: ProviderDescriptor
        var connectionId: UUID
        var sessionTask: Task<Session, Error>
        var session: Session?
    }

    private let llmFactory: LlmCapabilityFactory
    private let sttFactory: SttCapabilityFactory
    private let ttsFactory: TtsCapabilityFactory
    private let policy: SessionPolicy
    private let logger: Logger

    private var selection = CapabilitySessionSelection()
    private var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]
    private let sessionStateRegistry = SessionRegistry()
    private var llmConnection: ConnectionEntry<LlmSession>?
    private var sttConnection: ConnectionEntry<SttSession>?
    private var ttsConnection: ConnectionEntry<TtsSession>?

    init(
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy,
        logger: Logger = Logger(label: "CapabilitySessions")
    ) {
        self.llmFactory = llmFactory
        self.sttFactory = sttFactory
        self.ttsFactory = ttsFactory
        self.policy = policy
        self.logger = logger
    }

    deinit {
        observers.values.forEach { $0.finish() }
        observers.removeAll()
    }

    func updateSelection(_ selection: CapabilitySessionSelection) async throws {
        self.selection = selection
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
}

private extension CapabilitySessionRegistry {
    func addObserver(
        id: UUID,
        continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    ) {
        continuation.onTermination = { @Sendable _ in
            Task { await self.removeObserver(id: id) }
        }

        observers[id] = continuation

        for capability in Capability.allCases {
            let descriptor = selection.descriptor(for: capability)
            continuation.yield(.activeDescriptorChanged(capability: capability, descriptor: descriptor))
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

    @available(*, deprecated, message: "Legacy descriptor-based ensure. Will be replaced by ConnectionEntry orchestration.")
    func ensureSession(for capability: Capability) async throws {
        switch capability {
        case .llm:
            try await ensureLlmConnection(descriptor: selection.llm)
        case .stt:
            try await ensureSttConnection(descriptor: selection.stt)
        case .tts:
            try await ensureTtsConnection(descriptor: selection.tts)
        }
    }

    func ensureLlmConnection(descriptor: ProviderDescriptor?) async throws {
        if let descriptor {
            if let current = llmConnection, current.descriptor == descriptor {
                return
            }
            await teardownLlmConnection(reason: .selectionChanged, transitioningToNewDescriptor: true)
            await startLlmConnection(descriptor: descriptor)
        } else {
            await teardownLlmConnection(reason: .selectionChanged)
        }
    }

    func ensureSttConnection(descriptor: ProviderDescriptor?) async throws {
        if let descriptor {
            if let current = sttConnection, current.descriptor == descriptor {
                return
            }
            await teardownSttConnection(reason: .selectionChanged, transitioningToNewDescriptor: true)
            await startSttConnection(descriptor: descriptor)
        } else {
            await teardownSttConnection(reason: .selectionChanged)
        }
    }

    func ensureTtsConnection(descriptor: ProviderDescriptor?) async throws {
        if let descriptor {
            if let current = ttsConnection, current.descriptor == descriptor {
                return
            }
            await teardownTtsConnection(reason: .selectionChanged, transitioningToNewDescriptor: true)
            await startTtsConnection(descriptor: descriptor)
        } else {
            await teardownTtsConnection(reason: .selectionChanged)
        }
    }

    func startLlmConnection(descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeDescriptorChanged(capability: .llm, descriptor: descriptor))
        let snapshot = makeSnapshot(capability: .llm, descriptor: descriptor)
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

        llmConnection = ConnectionEntry(descriptor: descriptor, connectionId: connectionId, sessionTask: task, session: nil)

        Task {
            do {
                let session = try await task.value
                await self.finishLlmConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishLlmConnectionFailure(connectionId: connectionId, descriptor: descriptor, error: error)
            }
        }
    }

    func startSttConnection(descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeDescriptorChanged(capability: .stt, descriptor: descriptor))
        let snapshot = makeSnapshot(capability: .stt, descriptor: descriptor)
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

        sttConnection = ConnectionEntry(descriptor: descriptor, connectionId: connectionId, sessionTask: task, session: nil)

        Task {
            do {
                let session = try await task.value
                await self.finishSttConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishSttConnectionFailure(connectionId: connectionId, descriptor: descriptor, error: error)
            }
        }
    }

    func startTtsConnection(descriptor: ProviderDescriptor) async {
        let connectionId = UUID()
        publish(.activeDescriptorChanged(capability: .tts, descriptor: descriptor))
        let snapshot = makeSnapshot(capability: .tts, descriptor: descriptor)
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

        ttsConnection = ConnectionEntry(descriptor: descriptor, connectionId: connectionId, sessionTask: task, session: nil)

        Task {
            do {
                let session = try await task.value
                await self.finishTtsConnectionSuccess(connectionId: connectionId, session: session)
            } catch {
                await self.finishTtsConnectionFailure(connectionId: connectionId, descriptor: descriptor, error: error)
            }
        }
    }

    func finishLlmConnectionSuccess(connectionId: UUID, session: LlmSession) async {
        guard var entry = llmConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        llmConnection = entry
        await updateState(for: .llm) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .connected
            state.failure = nil
        }
    }

    func finishSttConnectionSuccess(connectionId: UUID, session: SttSession) async {
        guard var entry = sttConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        sttConnection = entry
        await updateState(for: .stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .connected
            state.failure = nil
        }
    }

    func finishTtsConnectionSuccess(connectionId: UUID, session: TtsSession) async {
        guard var entry = ttsConnection, entry.connectionId == connectionId else {
            await session.teardown()
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        ttsConnection = entry
        await updateState(for: .tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .connected
            state.failure = nil
        }
    }

    func finishLlmConnectionFailure(connectionId: UUID, descriptor: ProviderDescriptor, error: Error) async {
        guard let entry = llmConnection, entry.connectionId == connectionId else { return }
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
        logger.error("Failed to start LLM session", metadata: [
            "providerID": .string(descriptor.id.uuidString)
        ])
    }

    func finishSttConnectionFailure(connectionId: UUID, descriptor: ProviderDescriptor, error: Error) async {
        guard let entry = sttConnection, entry.connectionId == connectionId else { return }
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
        logger.error("Failed to start STT session", metadata: [
            "providerID": .string(descriptor.id.uuidString)
        ])
    }

    func finishTtsConnectionFailure(connectionId: UUID, descriptor: ProviderDescriptor, error: Error) async {
        guard let entry = ttsConnection, entry.connectionId == connectionId else { return }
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
        logger.error("Failed to start TTS session", metadata: [
            "providerID": .string(descriptor.id.uuidString)
        ])
    }

    func teardownLlmConnection(reason: SessionDisconnectReason, transitioningToNewDescriptor: Bool = false) async {
        guard let entry = llmConnection else { return }
        llmConnection = nil
        let connectionId = entry.connectionId
        await updateState(for: .llm) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        await sessionStateRegistry.publishWillDisconnect(capability: .llm, connectionId: connectionId, reason: reason)
        publish(.willDisconnect(
            capability: .llm,
            descriptor: entry.descriptor,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewDescriptor == false {
            await updateState(for: .llm) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeDescriptorChanged(capability: .llm, descriptor: nil))
        }
    }

    func teardownSttConnection(reason: SessionDisconnectReason, transitioningToNewDescriptor: Bool = false) async {
        guard let entry = sttConnection else { return }
        sttConnection = nil
        let connectionId = entry.connectionId
        await updateState(for: .stt) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        await sessionStateRegistry.publishWillDisconnect(capability: .stt, connectionId: connectionId, reason: reason)
        publish(.willDisconnect(
            capability: .stt,
            descriptor: entry.descriptor,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewDescriptor == false {
            await updateState(for: .stt) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeDescriptorChanged(capability: .stt, descriptor: nil))
        }
    }

    func teardownTtsConnection(reason: SessionDisconnectReason, transitioningToNewDescriptor: Bool = false) async {
        guard let entry = ttsConnection else { return }
        ttsConnection = nil
        let connectionId = entry.connectionId
        await updateState(for: .tts) { state in
            guard state.connectionId == connectionId else { return }
            state.phase = .disconnecting
            state.failure = nil
        }
        await sessionStateRegistry.publishWillDisconnect(capability: .tts, connectionId: connectionId, reason: reason)
        publish(.willDisconnect(
            capability: .tts,
            descriptor: entry.descriptor,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown()
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown()
        }
        if transitioningToNewDescriptor == false {
            await updateState(for: .tts) { state in
                guard state.connectionId == connectionId else { return }
                state.phase = .idle
                state.connectionId = nil
                state.provider = nil
                state.failure = nil
            }
            publish(.activeDescriptorChanged(capability: .tts, descriptor: nil))
        }
    }

    @discardableResult
    func updateState(for capability: Capability, _ mutation: @Sendable (inout SessionState) -> Void) async -> SessionState {
        await sessionStateRegistry.updateState(for: capability, mutation: mutation)
    }

    func makeSnapshot(capability: Capability, descriptor: ProviderDescriptor) -> ProviderSnapshot {
        ProviderSnapshot(
            id: descriptor.id,
            capability: capability,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            updatedAt: .now
        )
    }
}
