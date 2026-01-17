import Dependencies
import Foundation
import Network
import XCTestDynamicOverlay

enum ReachabilityStatus: String, Sendable, Equatable {
    case satisfied
    case unsatisfied
    case requiresConnection
}

struct ReachabilityClient: Sendable {
    var observe: @Sendable () -> AsyncStream<ReachabilityStatus>
}

extension ReachabilityClient {
    static let unimplemented = Self(
        observe: {
            XCTFail("ReachabilityClient.observe is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    static let live = Self(
        observe: {
            AsyncStream { continuation in
                let monitor = NWPathMonitor()
                let queue = DispatchQueue(label: "ReachabilityClient.Monitor")

                monitor.pathUpdateHandler = { path in
                    continuation.yield(Self.status(from: path.status))
                }
                monitor.start(queue: queue)

                queue.async {
                    continuation.yield(Self.status(from: monitor.currentPath.status))
                }

                continuation.onTermination = { _ in
                    monitor.cancel()
                }
            }
        }
    )

    private static func status(from status: NWPath.Status) -> ReachabilityStatus {
        switch status {
        case .satisfied:
            return .satisfied
        case .unsatisfied:
            return .unsatisfied
        case .requiresConnection:
            return .requiresConnection
        @unknown default:
            return .unsatisfied
        }
    }
}

private enum ReachabilityClientKey: DependencyKey {
    static let liveValue = ReachabilityClient.live
    static let testValue = ReachabilityClient.unimplemented
    static let previewValue = ReachabilityClient.unimplemented
}

extension DependencyValues {
    var reachability: ReachabilityClient {
        get { self[ReachabilityClientKey.self] }
        set { self[ReachabilityClientKey.self] = newValue }
    }
}
