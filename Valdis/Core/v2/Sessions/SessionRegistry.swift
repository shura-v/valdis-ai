import Foundation
import Logging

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
    init(capability: Capability, providerID: UUID?, descriptor: ProviderDescriptor) {
        self.init(
            capability: capability,
            providerID: providerID,
            baseURL: descriptor.baseURL,
            connectionType: descriptor.connectionType
        )
    }
}

enum SessionRegistryError: Error, Equatable {
    case typeMismatch(expected: String, actual: String)
}

actor SessionRegistry {
    private struct ManagedSession: Sendable {
        var refCount: Int
        var session: any Sendable
        let typeID: ObjectIdentifier
        let typeName: String
        let teardown: (@Sendable (any Sendable) async -> Void)?

        mutating func increment() {
            refCount += 1
        }

        mutating func decrement() {
            refCount -= 1
        }

        func typedSession<Session: Sendable>(as _: Session.Type) throws -> Session {
            guard typeID == ObjectIdentifier(Session.self) else {
                throw SessionRegistryError.typeMismatch(
                    expected: String(reflecting: Session.self),
                    actual: typeName
                )
            }

            guard let value = session as? Session else {
                throw SessionRegistryError.typeMismatch(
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
    private let logger = Logger(label: "SessionRegistry")

    func acquire<Session: Sendable>(
        key: SessionKey,
        create: @escaping @Sendable () async throws -> Session,
        onTeardown: (@Sendable (Session) async -> Void)? = nil
    ) async throws -> Session {
        while true {
            if let entry = storage[key] {
                switch entry {
                case .ready(var managed):
                    let value = try managed.typedSession(as: Session.self)
                    managed.increment()
                    storage[key] = .ready(managed)
                    return value
                case .creating(let creation):
                    logger.warning(
                        "Concurrent acquire while session is still creating",
                        metadata: metadata(for: key)
                    )
                    do {
                        let managed = try await creation.task.value
                        if case .creating = storage[key] {
                            storage[key] = .ready(managed)
                        }
                    } catch {
                        storage.removeValue(forKey: key)
                        throw error
                    }
                    continue
                }
            }

            let creationTask: Task<ManagedSession, Error> = Task<ManagedSession, Error> {
                () async throws -> ManagedSession in
                let session = try await create()

                let teardown: (@Sendable (any Sendable) async -> Void)? = onTeardown.map { teardown in
                    return { @Sendable (value: any Sendable) async -> Void in
                        guard let typed = value as? Session else { return }
                        await teardown(typed)
                    }
                }

                return ManagedSession(
                    refCount: 1,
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
                let value = try managed.typedSession(as: Session.self)
                return value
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
            logger.warning(
                "Release called before session finished creating",
                metadata: metadata(for: key)
            )
        case .ready(var managed):
            managed.decrement()
            if managed.refCount <= 0 {
                storage.removeValue(forKey: key)
                let teardown = managed.teardown
                let session = managed.session
                if let teardown {
                    await teardown(session)
                }
            } else {
                storage[key] = .ready(managed)
            }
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
