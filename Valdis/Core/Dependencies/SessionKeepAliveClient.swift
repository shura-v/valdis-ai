import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct SessionKeepAliveClient: Sendable {
    var retain: @Sendable (_ descriptor: ProviderDescriptor) async throws -> Void
    var release: @Sendable (_ descriptor: ProviderDescriptor) async -> Void
    var reset: @Sendable () async -> Void
}

extension SessionKeepAliveClient {
    static let unimplemented = Self(
        retain: { _ in
            XCTFail("SessionKeepAliveClient.retain is unimplemented")
        },
        release: { _ in
            XCTFail("SessionKeepAliveClient.release is unimplemented")
        },
        reset: {
            XCTFail("SessionKeepAliveClient.reset is unimplemented")
        }
    )

    static let testValue = Self(
        retain: { _ in },
        release: { _ in },
        reset: {}
    )
}

extension SessionKeepAliveClient {
    static func live(
        registry: LegacySessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        logger: Logger = Logger(label: "SessionKeepAlive"),
        sessionEvents: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)? = nil
    ) -> Self {
        let manager = SessionKeepAliveManager(
            registry: registry,
            capabilityFactory: capabilityFactory,
            policy: policy,
            logger: logger,
            sessionEvents: sessionEvents
        )
        return Self(
            retain: { descriptor in
                try await manager.retain(descriptor: descriptor)
            },
            release: { descriptor in
                await manager.release(descriptor: descriptor)
            },
            reset: {
                await manager.reset()
            }
        )
    }
}

private actor SessionKeepAliveManager {
    private struct Lease {
        var state: State
        var listener: Task<Void, Never>?
    }

    private enum State {
        case acquiring(Task<LlmSession, Error>, refCount: Int)
        case ready(session: LlmSession, refCount: Int)
    }

    private let registry: LegacySessionRegistry
    private let capabilityFactory: LlmCapabilityFactory
    private let policy: SessionPolicy
    private let logger: Logger
    private let sessionEventsProvider: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)?

    private var leases: [SessionKey: Lease] = [:]
    private var capabilityEventsTask: Task<Void, Never>?

    init(
        registry: LegacySessionRegistry,
        capabilityFactory: LlmCapabilityFactory,
        policy: SessionPolicy,
        logger: Logger,
        sessionEvents: (@Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>)?
    ) {
        self.registry = registry
        self.capabilityFactory = capabilityFactory
        self.policy = policy
        self.logger = logger
        self.sessionEventsProvider = sessionEvents
        self.capabilityEventsTask = nil
        Task { [weak self] in
            await self?.startCapabilityEventsListenerIfNeeded()
        }
    }

    func retain(descriptor: ProviderDescriptor) async throws {
        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        if var lease = leases[key] {
            switch lease.state {
            case let .acquiring(task, refCount):
                let updatedCount = refCount + 1
                lease.state = .acquiring(task, refCount: updatedCount)
                leases[key] = lease
                let session = try await task.value
                await promoteLease(key: key, session: session, refCount: updatedCount)
            case let .ready(session, refCount):
                lease.state = .ready(session: session, refCount: refCount + 1)
                leases[key] = lease
            }
            return
        }

        let snapshot = ProviderSnapshot(
            id: descriptor.id,
            capability: .llm,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            credentials: descriptor.credentials,
            updatedAt: .now
        )

        let creationTask = Task<LlmSession, Error> { [registry, capabilityFactory, policy, logger] in
            do {
                let session = try await registry.acquire(
                    key: key,
                    create: {
                        let capability = try await capabilityFactory.make(snapshot)
                        return LlmSession(
                            snapshot: snapshot,
                            capability: capability,
                            policy: policy
                        )
                    },
                    onTeardown: { (session: LlmSession) in
                        await session.teardown()
                    }
                )
                return session
            } catch {
                logger.error(
                    "Failed to acquire keep-alive session",
                    metadata: [
                        "providerID": .string(descriptor.id.uuidString),
                        "baseURL": .string(descriptor.baseURL),
                        "error": .string(String(describing: error))
                    ]
                )
                throw error
            }
        }

        leases[key] = Lease(state: .acquiring(creationTask, refCount: 1), listener: nil)

        do {
            let session = try await creationTask.value
            if let lease = leases[key] {
                switch lease.state {
                case let .acquiring(_, refCount):
                    await promoteLease(key: key, session: session, refCount: refCount)
                case .ready:
                    // Already promoted elsewhere.
                    break
                }
            } else {
                await registry.release(key: key)
            }
        } catch {
            leases.removeValue(forKey: key)
            throw error
        }
    }

    func release(descriptor: ProviderDescriptor) async {
        let key = SessionKey(
            capability: .llm,
            providerID: descriptor.id,
            descriptor: descriptor
        )

        guard var lease = leases[key] else { return }

        switch lease.state {
        case let .acquiring(task, refCount):
            let remaining = refCount - 1
            if remaining <= 0 {
                leases.removeValue(forKey: key)
                cancelListener(task: lease.listener)
                do {
                    _ = try await task.value
                    await registry.release(key: key)
                    await registry.reset(capability: .llm)
                    cancelListener(task: lease.listener)
                } catch {
                    task.cancel()
                }
            } else {
                lease.state = .acquiring(task, refCount: remaining)
                leases[key] = lease
            }

        case let .ready(session, refCount):
            let remaining = refCount - 1
            if remaining <= 0 {
                leases.removeValue(forKey: key)
                cancelListener(task: lease.listener)
                await registry.release(key: key)
                await registry.reset(capability: .llm)
            } else {
                lease.state = .ready(session: session, refCount: remaining)
                leases[key] = lease
            }
        }
    }

    func reset() async {
        let entries = leases
        leases.removeAll()
        await registry.reset(capability: .llm)
        for (key, lease) in entries {
            switch lease.state {
            case let .acquiring(task, _):
                cancelListener(task: lease.listener)
                do {
                    _ = try await task.value
                    await registry.release(key: key)
                    cancelListener(task: lease.listener)
                } catch {
                    task.cancel()
                }
            case .ready(_, _):
                cancelListener(task: lease.listener)
                await registry.release(key: key)
            }
        }
    }

    deinit {
        capabilityEventsTask?.cancel()
    }
}

private extension SessionKeepAliveManager {
    func startCapabilityEventsListenerIfNeeded() async {
        guard capabilityEventsTask == nil, let sessionEventsProvider else { return }
        capabilityEventsTask = Task { [weak self] in
            let stream = await sessionEventsProvider()
            var iterator = stream.makeAsyncIterator()
            while Task.isCancelled == false, let event = await iterator.next() {
                guard let self else { break }
                await self.handleCapabilityEvent(event)
            }
        }
    }

    func handleCapabilityEvent(_ event: CapabilitySessionRegistryEvent) async {
        switch event {
        case let .willDisconnect(capability, provider, reason):
            guard capability == .llm else { return }
            let descriptor = ProviderDescriptor(
                id: provider.id,
                kind: provider.kind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef,
                credentials: nil,
                authKind: provider.authKind
            )
            switch reason {
            case .selectionChanged, .explicitReset:
                await release(descriptor: descriptor)
            case .idleEviction, .networkLost:
                await release(descriptor: descriptor)
            }
        case let .activeProviderChanged(capability, provider):
            guard capability == .llm, provider == nil else { return }
            await reset()
        }
    }

    func promoteLease(key: SessionKey, session: LlmSession, refCount: Int) async {
        let existing = leases[key]

        let existingState = existing?.state
        let existingRefCount: Int
        let sessionToUse: LlmSession

        switch existingState {
        case let .ready(existingSession, storedCount):
            existingRefCount = storedCount
            sessionToUse = existingSession
        case let .acquiring(_, storedCount):
            existingRefCount = storedCount
            sessionToUse = session
        case .none:
            existingRefCount = 0
            sessionToUse = session
        }

        let targetCount = max(refCount, existingRefCount)

        var listener = existing?.listener
        if listener == nil {
            listener = startListener(for: sessionToUse)
        }

        leases[key] = Lease(
            state: .ready(session: sessionToUse, refCount: targetCount),
            listener: listener
        )
    }

    func startListener(for _: LlmSession) -> Task<Void, Never> {
        Task {
            while Task.isCancelled == false {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    func cancelListener(task: Task<Void, Never>?) {
        task?.cancel()
    }
}

private enum SessionKeepAliveClientKey: DependencyKey {
    static let liveValue = SessionKeepAliveClient.unimplemented
    static let testValue = SessionKeepAliveClient.testValue
}

extension DependencyValues {
    var sessionKeepAlive: SessionKeepAliveClient {
        get { self[SessionKeepAliveClientKey.self] }
        set { self[SessionKeepAliveClientKey.self] = newValue }
    }
}
