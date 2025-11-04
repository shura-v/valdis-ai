import Foundation
import Logging

@available(*, deprecated, message: "Legacy descriptor-based session key; replace with ConnectionEntry identifiers.")
struct SessionKey: Hashable, Sendable {
    var capability: Capability
    var providerID: UUID?
    var baseURL: String
    var connectionType: ConnectionType

    init(
        capability: Capability,
        providerID: UUID?,
        baseURL: String,
        connectionType: ConnectionType
    ) {
        self.capability = capability
        self.providerID = providerID
        self.baseURL = baseURL
        self.connectionType = connectionType
    }
}

extension SessionKey {
    @available(*, deprecated, message: "Legacy descriptor-based initialiser; switch to ProviderSnapshot/ConnectionEntry.")
    init(capability: Capability, providerID: UUID?, descriptor: ProviderDescriptor) {
        self.init(
            capability: capability,
            providerID: providerID,
            baseURL: descriptor.baseURL,
            connectionType: descriptor.connectionType
        )
    }
}

enum LegacySessionRegistryError: Error, Equatable {
    case typeMismatch(expected: String, actual: String)
}

@available(*, deprecated, message: "Legacy session manager — use CapabilitySessionRegistry with ConnectionEntry.")
actor LegacySessionRegistry {
    private struct ManagedSession: Sendable {
        let session: any Sendable
        let typeID: ObjectIdentifier
        let typeName: String
        let teardown: (@Sendable (any Sendable) async -> Void)?

        func typedSession<Session: Sendable>(as _: Session.Type) throws -> Session {
            guard typeID == ObjectIdentifier(Session.self) else {
                throw LegacySessionRegistryError.typeMismatch(
                    expected: String(reflecting: Session.self),
                    actual: typeName
                )
            }

            guard let value = session as? Session else {
                throw LegacySessionRegistryError.typeMismatch(
                    expected: String(reflecting: Session.self),
                    actual: typeName
                )
            }

            return value
        }
    }

    private struct CreationState {
        let task: Task<ManagedSession, Error>
    }

    private enum Entry {
        case creating(CreationState)
        case ready(ManagedSession)
    }

    private var storage: [SessionKey: Entry] = [:]
    private let logger = Logger(label: "LegacySessionRegistry")

    func acquire<Session: Sendable>(
        key: SessionKey,
        create: @escaping @Sendable () async throws -> Session,
        onTeardown: (@Sendable (Session) async -> Void)? = nil
    ) async throws -> Session {
        while true {
            if let entry = storage[key] {
                switch entry {
                case .ready(let managed):
                    return try managed.typedSession(as: Session.self)
                case .creating(let creation):
                    do {
                        let managed = try await creation.task.value
                        if case let .creating(state) = storage[key], state.task == creation.task {
                            storage[key] = .ready(managed)
                        }
                    } catch {
                        storage.removeValue(forKey: key)
                        throw error
                    }
                    continue
                }
            }

            let creationTask: Task<ManagedSession, Error> = Task {
                let session = try await create()

                let teardown: (@Sendable (any Sendable) async -> Void)? = onTeardown.map { teardown in
                    return { @Sendable (value: any Sendable) async -> Void in
                        guard let typed = value as? Session else { return }
                        await teardown(typed)
                    }
                }

                return ManagedSession(
                    session: session,
                    typeID: ObjectIdentifier(Session.self),
                    typeName: String(reflecting: Session.self),
                    teardown: teardown
                )
            }

            storage[key] = .creating(CreationState(task: creationTask))

            do {
                let managed = try await creationTask.value
                storage[key] = .ready(managed)
                return try managed.typedSession(as: Session.self)
            } catch {
                storage.removeValue(forKey: key)
                throw error
            }
        }
    }

    func withSession<Session: Sendable, R>(
        key: SessionKey,
        create: @escaping @Sendable () async throws -> Session,
        onTeardown: (@Sendable (Session) async -> Void)? = nil,
        _ body: @Sendable (Session) async throws -> R
    ) async throws -> R {
        let session = try await acquire(key: key, create: create, onTeardown: onTeardown)
        defer {
            Task { await self.release(key: key) }
        }
        return try await body(session)
    }

    func release(key: SessionKey) async {
        guard let entry = storage[key] else { return }

        switch entry {
        case .creating:
            logger.debug(
                "Release called while session is creating",
                metadata: metadata(for: key)
            )
        case .ready:
            logger.debug(
                "Release ignored; session kept alive",
                metadata: metadata(for: key)
            )
        }
    }

    func existingSession<Session: Sendable>(
        key: SessionKey,
        as _: Session.Type
    ) async -> Session? {
        guard let entry = storage[key] else { return nil }

        switch entry {
        case .creating:
            return nil
        case .ready(let managed):
            return try? managed.typedSession(as: Session.self)
        }
    }

    func reset(capability: Capability) async {
        let targets = storage.filter { $0.key.capability == capability }
        for key in targets.keys {
            storage.removeValue(forKey: key)
        }

        for (_, entry) in targets {
            switch entry {
            case .creating(let creation):
                creation.task.cancel()
            case .ready(let managed):
                if let teardown = managed.teardown {
                    await teardown(managed.session)
                }
            }
        }
    }

    private func metadata(for key: SessionKey) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "capability": .string(String(describing: key.capability)),
            "baseURL": .string(key.baseURL),
            "connectionType": .string(String(describing: key.connectionType))
        ]
        if let providerID = key.providerID {
            metadata["providerID"] = .string(providerID.uuidString)
        }
        return metadata
    }
}
