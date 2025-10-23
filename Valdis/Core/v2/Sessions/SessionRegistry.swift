import Foundation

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
    private struct ManagedSession {
        var refCount: Int
        var session: Any
        let typeID: ObjectIdentifier
        let typeName: String
        let teardown: (@Sendable (Any) async -> Void)?

        mutating func increment() {
            refCount += 1
        }

        mutating func decrement() {
            refCount -= 1
        }

        func typedSession<Session>(as _: Session.Type) throws -> Session {
            guard typeID == ObjectIdentifier(Session.self) else {
                throw SessionRegistryError.typeMismatch(
                    expected: typeName,
                    actual: String(reflecting: Session.self)
                )
            }

            guard let value = session as? Session else {
                throw SessionRegistryError.typeMismatch(
                    expected: typeName,
                    actual: String(reflecting: Session.self)
                )
            }

            return value
        }

        func performTeardown() async {
            guard let teardown else { return }
            await teardown(session)
        }
    }

    private var storage: [SessionKey: ManagedSession] = [:]

    func acquire<Session: Sendable>(
        key: SessionKey,
        create: @Sendable () async throws -> Session,
        onTeardown: (@Sendable (Session) async -> Void)? = nil
    ) async throws -> Session {
        if var entry = storage[key] {
            let value = try entry.typedSession(as: Session.self)
            entry.increment()
            storage[key] = entry
            return value
        }

        let session = try await create()
        let entry = ManagedSession(
            refCount: 1,
            session: session,
            typeID: ObjectIdentifier(Session.self),
            typeName: String(reflecting: Session.self),
            teardown: onTeardown.map { teardown in
                { any in
                    guard let typed = any as? Session else { return }
                    await teardown(typed)
                }
            }
        )
        storage[key] = entry
        return session
    }

    func release(key: SessionKey) async {
        guard var entry = storage[key] else { return }
        entry.decrement()
        if entry.refCount <= 0 {
            storage.removeValue(forKey: key)
            await entry.performTeardown()
        } else {
            storage[key] = entry
        }
    }
}
