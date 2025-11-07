import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct SessionKeepAliveClient: Sendable {
    var retain: @Sendable (_ provider: ProviderSnapshot) async throws -> Void
    var release: @Sendable (_ provider: ProviderSnapshot) async -> Void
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
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger = Logger(label: "SessionKeepAlive")
    ) -> Self {
        let manager = SessionKeepAliveManager(
            capabilitySessions: capabilitySessions,
            logger: logger
        )

        return Self(
            retain: { provider in
                try await manager.retain(provider: provider)
            },
            release: { provider in
                await manager.release(provider: provider)
            },
            reset: {
                await manager.reset()
            }
        )
    }
}

private actor SessionKeepAliveManager {
    private struct Lease {
        var snapshot: ProviderSnapshot
        var refCount: Int
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let logger: Logger
    private var leases: [UUID: Lease] = [:]

    init(
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger
    ) {
        self.capabilitySessions = capabilitySessions
        self.logger = logger
    }

    func retain(provider: ProviderSnapshot) async throws {
        if var lease = leases[provider.id] {
            lease.refCount += 1
            lease.snapshot = provider
            leases[provider.id] = lease
            logger.debug(
                "Incremented keep-alive lease",
                metadata: metadata(for: provider, refCount: lease.refCount)
            )
            return
        }

        leases[provider.id] = Lease(snapshot: provider, refCount: 1)
        logger.debug(
            "Created keep-alive lease",
            metadata: metadata(for: provider, refCount: 1)
        )
    }

    func release(provider: ProviderSnapshot) async {
        guard var lease = leases[provider.id] else {
            logger.debug(
                "Ignoring keep-alive release for unknown provider",
                metadata: metadata(for: provider, refCount: 0)
            )
            return
        }

        lease.refCount -= 1
        if lease.refCount > 0 {
            leases[provider.id] = lease
            logger.debug(
                "Decremented keep-alive lease",
                metadata: metadata(for: provider, refCount: lease.refCount)
            )
            return
        }

        leases.removeValue(forKey: provider.id)
        logger.debug(
            "Releasing keep-alive lease",
            metadata: metadata(for: provider, refCount: 0)
        )
        await capabilitySessions.reset(.llm)
    }

    func reset() async {
        if leases.isEmpty == false {
            logger.debug("Resetting keep-alive leases", metadata: [
                "count": .string("\(leases.count)")
            ])
            leases.removeAll()
        } else {
            logger.debug("Resetting keep-alive with no active leases")
        }
        await capabilitySessions.reset(.llm)
    }

    private func metadata(for provider: ProviderSnapshot, refCount: Int) -> Logger.Metadata {
        [
            "providerID": .string(provider.id.uuidString),
            "baseURL": .string(provider.baseURL),
            "kind": .string(provider.kind.rawValue),
            "refCount": .string("\(refCount)")
        ]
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
