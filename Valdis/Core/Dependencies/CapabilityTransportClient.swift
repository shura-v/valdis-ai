import Dependencies
import Foundation
import XCTestDynamicOverlay

enum CapabilityTransportEvent: Equatable, Sendable {
    case connecting(connectionId: UUID)
    case ready(connectionId: UUID)
    case failed(connectionId: UUID?, failure: CapabilityTransportFailure)
    case stopped(connectionId: UUID?)
}

struct CapabilityTransportClient: Sendable {
    var start: @Sendable (_ capability: Capability, _ provider: ProviderSnapshot) async throws -> AsyncStream<CapabilityTransportEvent>
    var stop: @Sendable (_ capability: Capability) async -> Void
}

extension CapabilityTransportClient {
    static let unimplemented = Self(
        start: { capability, _ in
            XCTFail("CapabilityTransportClient.start(\(capability)) is unimplemented")
            return AsyncStream { $0.finish() }
        },
        stop: { capability in
            XCTFail("CapabilityTransportClient.stop(\(capability)) is unimplemented")
        }
    )

    static func placeholder() -> Self {
        let placeholder = CapabilityTransportPlaceholder()
        return Self(
            start: { capability, provider in
                try await placeholder.start(capability: capability, provider: provider)
            },
            stop: { capability in
                await placeholder.stop(capability: capability)
            }
        )
    }
}

private actor CapabilityTransportPlaceholder {
    private var continuations: [Capability: AsyncStream<CapabilityTransportEvent>.Continuation] = [:]
    private var connectionIds: [Capability: UUID] = [:]

    func start(
        capability: Capability,
        provider: ProviderSnapshot
    ) throws -> AsyncStream<CapabilityTransportEvent> {
        AsyncStream { continuation in
            let connectionId = UUID()
            connectionIds[capability] = connectionId
            continuation.yield(.connecting(connectionId: connectionId))
            if provider.requiresConnection {
                continuation.yield(.ready(connectionId: connectionId))
            } else {
                continuation.yield(.stopped(connectionId: nil))
                continuation.finish()
                return
            }

            continuations[capability] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.clear(capability: capability) }
            }
        }
    }

    func stop(capability: Capability) {
        guard let continuation = continuations[capability] else { return }
        continuation.yield(.stopped(connectionId: connectionIds[capability]))
        continuation.finish()
        clear(capability: capability)
    }

    private func clear(capability: Capability) {
        continuations.removeValue(forKey: capability)
        connectionIds.removeValue(forKey: capability)
    }
}

private enum CapabilityTransportClientKey: DependencyKey, TestDependencyKey {
    static let liveValue: CapabilityTransportClient = .placeholder()
    static let testValue: CapabilityTransportClient = .unimplemented
    static let previewValue: CapabilityTransportClient = .placeholder()
}

extension DependencyValues {
    var capabilityTransport: CapabilityTransportClient {
        get { self[CapabilityTransportClientKey.self] }
        set { self[CapabilityTransportClientKey.self] = newValue }
    }
}
