import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

enum CapabilityEvent: Sendable, Equatable {
    case roleSelectionUpdated(Capability)
    case installableUpdated(Capability)
}

struct CapabilityEvents: Sendable {
    var subscribe: @Sendable () -> AsyncStream<CapabilityEvent>
    var emit: @Sendable (CapabilityEvent) -> Void
}

extension CapabilityEvents {
    static func live() -> Self {
        let center = CapabilityEventsCenter()
        return Self(
            subscribe: { center.subscribe() },
            emit: { event in center.emit(event) }
        )
    }

    static let noop = Self(
        subscribe: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        emit: { _ in }
    )

    static let unimplemented = Self(
        subscribe: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        emit: { _ in
            XCTFail("CapabilityEvents.emit is unimplemented")
        }
    )
}

private final class CapabilityEventsCenter: @unchecked Sendable {
    private var continuations: [UUID: AsyncStream<CapabilityEvent>.Continuation] = [:]
    private let lock = NSLock()

    func subscribe() -> AsyncStream<CapabilityEvent> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.remove(id: id)
            }
        }
    }

    func emit(_ event: CapabilityEvent) {
        lock.lock()
        let targets = Array(continuations.values)
        lock.unlock()
        for continuation in targets {
            continuation.yield(event)
        }
    }

    private func remove(id: UUID) {
        lock.lock()
        continuations[id] = nil
        lock.unlock()
    }
}

extension DependencyValues {
    var capabilityEvents: CapabilityEvents {
        get { self[CapabilityEventsKey.self] }
        set { self[CapabilityEventsKey.self] = newValue }
    }
}

private enum CapabilityEventsKey: DependencyKey {
    static let liveValue: CapabilityEvents = .noop
    static let testValue: CapabilityEvents = .noop
    static let previewValue: CapabilityEvents = .noop
}
