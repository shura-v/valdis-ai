import CoreLocation
import Dependencies
import Foundation
import IssueReporting

enum LocationAuthorizationStatus: String, Sendable, Equatable {
    case denied
    case authorized

    var allowsLocationToolExecution: Bool {
        self == .authorized
    }
}

struct LocationAuthorizationClient: Sendable {
    var current: @Sendable () async -> LocationAuthorizationStatus
    var observe: @Sendable () -> AsyncStream<LocationAuthorizationStatus>
    var requestAuthorization: @Sendable () async -> Void
}

extension LocationAuthorizationClient {
    static let unimplemented = Self(
        current: {
            reportIssue("LocationAuthorizationClient.current is unimplemented")
            return .denied
        },
        observe: {
            reportIssue("LocationAuthorizationClient.observe is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        requestAuthorization: {
            reportIssue("LocationAuthorizationClient.requestAuthorization is unimplemented")
        }
    )

    static let live = Self(
        current: {
            if DemoCurrentLocationOverride.resolve(arguments: CommandLine.arguments).forcesLocationAuthorization {
                return .authorized
            }
            return await MainActor.run {
                LocationAuthorizationMonitor.shared.currentStatus()
            }
        },
        observe: {
            if DemoCurrentLocationOverride.resolve(arguments: CommandLine.arguments).forcesLocationAuthorization {
                return AsyncStream { continuation in
                    continuation.yield(.authorized)
                    continuation.finish()
                }
            }
            return AsyncStream { continuation in
                let observerID = UUID()
                let addTask = Task { @MainActor in
                    LocationAuthorizationMonitor.shared.addObserver(
                        observerID,
                        continuation: continuation
                    )
                }
                continuation.onTermination = { _ in
                    addTask.cancel()
                    Task { @MainActor in
                        LocationAuthorizationMonitor.shared.removeObserver(observerID)
                    }
                }
            }
        },
        requestAuthorization: {
            if DemoCurrentLocationOverride.resolve(arguments: CommandLine.arguments).forcesLocationAuthorization {
                return
            }
            await MainActor.run {
                LocationAuthorizationMonitor.shared.requestAuthorization()
            }
        }
    )

    static let testValue = Self(
        current: { .authorized },
        observe: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        requestAuthorization: {}
    )
}

private enum LocationAuthorizationClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = LocationAuthorizationClient.live
    static let testValue = LocationAuthorizationClient.testValue
    static let previewValue = LocationAuthorizationClient.testValue
}

extension DependencyValues {
    var locationAuthorization: LocationAuthorizationClient {
        get { self[LocationAuthorizationClientKey.self] }
        set { self[LocationAuthorizationClientKey.self] = newValue }
    }
}

@MainActor
private final class LocationAuthorizationMonitor: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = LocationAuthorizationMonitor()

    private let manager = CLLocationManager()
    private var observers: [UUID: AsyncStream<LocationAuthorizationStatus>.Continuation] = [:]
    private var cancelledObserverIDs: Set<UUID> = []

    private override init() {
        super.init()
        manager.delegate = self
    }

    func currentStatus() -> LocationAuthorizationStatus {
        Self.mapStatus(manager.authorizationStatus)
    }

    func addObserver(
        _ id: UUID,
        continuation: AsyncStream<LocationAuthorizationStatus>.Continuation
    ) {
        if Task.isCancelled {
            return
        }
        if cancelledObserverIDs.remove(id) != nil {
            return
        }
        observers[id] = continuation
        continuation.yield(currentStatus())
    }

    func removeObserver(_ id: UUID) {
        if observers.removeValue(forKey: id) == nil {
            cancelledObserverIDs.insert(id)
        }
    }

    func requestAuthorization() {
        manager.requestAlwaysAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = Self.mapStatus(manager.authorizationStatus)
        for continuation in observers.values {
            continuation.yield(status)
        }
    }

    private static func mapStatus(_ status: CLAuthorizationStatus) -> LocationAuthorizationStatus {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            return .authorized
        case .denied, .restricted, .notDetermined:
            return .denied
        @unknown default:
            return .denied
        }
    }
}
