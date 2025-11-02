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

enum CapabilitySessionDisconnectReason: Sendable, Equatable {
    case selectionChanged
    case explicitReset
    case idleEviction
}

@available(*, deprecated, message: "Will be replaced by SessionState-based events emitted from ConnectionEntry.")
enum CapabilitySessionRegistryEvent: Equatable, Sendable {
    case activeDescriptorChanged(capability: Capability, descriptor: ProviderDescriptor?) // TODO: replace with ProviderSnapshot/SessionState event
    case willDisconnect( // TODO: switch to connectionId-based event
        capability: Capability,
        descriptor: ProviderDescriptor, // TODO: drop descriptor once snapshots in place
        reason: CapabilitySessionDisconnectReason
    )
}

struct CapabilitySessionRegistryClient: Sendable {
    var updateSelection: @Sendable (CapabilitySessionSelection) async throws -> Void
    var events: @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>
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
    @available(*, deprecated, message: "Legacy descriptor-based entry. Will be replaced by ConnectionEntry with ProviderSnapshot.")
    private struct SessionEntry: Equatable, Sendable {
        var descriptor: ProviderDescriptor // TODO: drop descriptor once snapshots in place
        var key: SessionKey
    }

    private let sessionRegistry: SessionRegistry
    private let llmFactory: LlmCapabilityFactory
    private let sttFactory: SttCapabilityFactory
    private let ttsFactory: TtsCapabilityFactory
    private let policy: SessionPolicy
    private let logger: Logger

    private var selection = CapabilitySessionSelection()
    private var entries: [Capability: SessionEntry] = [:]
    private var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]

    init(
        sessionRegistry: SessionRegistry,
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy,
        logger: Logger = Logger(label: "CapabilitySessions")
    ) {
        self.sessionRegistry = sessionRegistry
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
        guard let entry = entries[.llm] else {
            logger.error("LLM session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
        }
        return try await acquireLlmSession(key: entry.key, descriptor: entry.descriptor)
    }

    @available(*, deprecated, message: "Direct session acquisition will be removed in favour of SessionState stream.")
    func sttSession() async throws -> SttSession {
        guard selection.stt != nil else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        try await ensureSession(for: .stt)
        guard let entry = entries[.stt] else {
            logger.error("STT session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        }
        return try await acquireSttSession(key: entry.key, descriptor: entry.descriptor)
    }

    @available(*, deprecated, message: "Direct session acquisition will be removed in favour of SessionState stream.")
    func ttsSession() async throws -> TtsSession {
        guard selection.tts != nil else {
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        try await ensureSession(for: .tts)
        guard let entry = entries[.tts] else {
            logger.error("TTS session missing after ensureSession")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        }
        return try await acquireTtsSession(key: entry.key, descriptor: entry.descriptor)
    }

    func reset(capability: Capability) async {
        guard let entry = entries.removeValue(forKey: capability) else {
            await sessionRegistry.reset(capability: capability)
            return
        }

        publish(.willDisconnect(
            capability: capability,
            descriptor: entry.descriptor,
            reason: .explicitReset
        ))

        await sessionRegistry.reset(capability: capability)
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingLLMSession() async -> LlmSession? {
        guard let entry = entries[.llm] else { return nil }
        return await sessionRegistry.existingSession(key: entry.key, as: LlmSession.self)
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingSTTSession() async -> SttSession? {
        guard let entry = entries[.stt] else { return nil }
        return await sessionRegistry.existingSession(key: entry.key, as: SttSession.self)
    }

    @available(*, deprecated, message: "Will be removed once health checks consume SessionState.")
    func existingTTSSession() async -> TtsSession? {
        guard let entry = entries[.tts] else { return nil }
        return await sessionRegistry.existingSession(key: entry.key, as: TtsSession.self)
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
        let descriptor = selection.descriptor(for: capability)
        let existing = entries[capability]

        switch (descriptor, existing) {
        case (nil, nil):
            return

        case let (nil, .some(entry)):
            publish(.willDisconnect(
                capability: capability,
                descriptor: entry.descriptor,
                reason: .selectionChanged
            ))
            entries.removeValue(forKey: capability)
            await sessionRegistry.reset(capability: capability)
            publish(.activeDescriptorChanged(capability: capability, descriptor: nil))

        case let (.some(descriptor), .none):
            publish(.activeDescriptorChanged(capability: capability, descriptor: descriptor))
            entries[capability] = try await createSessionEntry(for: capability, descriptor: descriptor)

        case let (.some(descriptor), .some(entry)):
            if entry.descriptor == descriptor {
                return
            }
            publish(.willDisconnect(
                capability: capability,
                descriptor: entry.descriptor,
                reason: .selectionChanged
            ))
            entries.removeValue(forKey: capability)
            await sessionRegistry.reset(capability: capability)
            publish(.activeDescriptorChanged(capability: capability, descriptor: descriptor))
            entries[capability] = try await createSessionEntry(for: capability, descriptor: descriptor)
        }
    }

    @available(*, deprecated, message: "Legacy descriptor-based session construction.")
    private func createSessionEntry(
        for capability: Capability,
        descriptor: ProviderDescriptor
    ) async throws -> SessionEntry {
        let key = SessionKey(
            capability: capability,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        switch capability {
        case .llm:
            _ = try await acquireLlmSession(key: key, descriptor: descriptor)
        case .stt:
            _ = try await acquireSttSession(key: key, descriptor: descriptor)
        case .tts:
            _ = try await acquireTtsSession(key: key, descriptor: descriptor)
        }

        return SessionEntry(descriptor: descriptor, key: key)
    }

    func acquireLlmSession(key: SessionKey, descriptor: ProviderDescriptor) async throws -> LlmSession {
        try await sessionRegistry.acquire(
            key: key,
            create: {
                let capability = try await self.llmFactory.make(descriptor)
                return LlmSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: self.policy
                )
            },
            onTeardown: { (session: LlmSession) async in
                await session.teardown()
            }
        )
    }

    func acquireSttSession(key: SessionKey, descriptor: ProviderDescriptor) async throws -> SttSession {
        try await sessionRegistry.acquire(
            key: key,
            create: {
                let capability = try await self.sttFactory.make(descriptor)
                return SttSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: self.policy
                )
            },
            onTeardown: { (session: SttSession) async in
                await session.teardown()
            }
        )
    }

    func acquireTtsSession(key: SessionKey, descriptor: ProviderDescriptor) async throws -> TtsSession {
        try await sessionRegistry.acquire(
            key: key,
            create: {
                let capability = try await self.ttsFactory.make(descriptor)
                return TtsSession(
                    descriptor: descriptor,
                    capability: capability,
                    policy: self.policy
                )
            },
            onTeardown: { (session: TtsSession) async in
                await session.teardown()
            }
        )
    }
}
