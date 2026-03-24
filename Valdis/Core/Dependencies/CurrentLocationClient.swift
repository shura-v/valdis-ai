import CoreLocation
import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct CurrentLocationFix: Sendable, Equatable {
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
}

struct CurrentLocationClient: Sendable {
    var requestOneShotFix: @Sendable () async throws -> CurrentLocationFix
}

extension CurrentLocationClient {
    static func liveRequestOneShotFix(
        arguments: [String]
    ) async throws -> CurrentLocationFix {
        switch DemoCurrentLocationOverride.resolve(arguments: arguments) {
        case let .valid(override):
            DemoCurrentLocationOverride.logger.info(
                "Using demo current location override",
                metadata: [
                    "latitude": .stringConvertible(override.latitude),
                    "longitude": .stringConvertible(override.longitude),
                    "horizontalAccuracy": .stringConvertible(override.horizontalAccuracy)
                ]
            )
            return override
        case let .invalid(rawValue):
            DemoCurrentLocationOverride.logger.error(
                "Rejecting invalid demo current location override",
                metadata: ["value": .string(rawValue)]
            )
            throw AppError(
                code: .location(.unavailable),
                details: AppErrorDetails([
                    "reason": "demo_location_override_invalid",
                    "demo_location_override": rawValue
                ])
            )
        case .absent:
            return try await OneShotLocationFixRequester.request()
        }
    }

    static let unimplemented = Self(
        requestOneShotFix: {
            XCTFail("CurrentLocationClient.requestOneShotFix is unimplemented")
            throw CancellationError()
        }
    )

    static let live = Self(
        requestOneShotFix: {
            try await liveRequestOneShotFix(arguments: CommandLine.arguments)
        }
    )
}

private enum CurrentLocationClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = CurrentLocationClient.live
    static let testValue = CurrentLocationClient.unimplemented
    static let previewValue = CurrentLocationClient.unimplemented
}

extension DependencyValues {
    var currentLocation: CurrentLocationClient {
        get { self[CurrentLocationClientKey.self] }
        set { self[CurrentLocationClientKey.self] = newValue }
    }
}

enum DemoCurrentLocationOverride: Equatable {
    case absent
    case valid(CurrentLocationFix)
    case invalid(String)

    static let logger = Logger(label: "CurrentLocationOverride")

    static func resolve(
        arguments: [String]
    ) -> Self {
        if let argumentValue = arguments.first(where: { $0.hasPrefix("--demo-location=") }) {
            let rawValue = String(argumentValue.dropFirst("--demo-location=".count))
            return parse(rawValue, source: "launch_argument")
        }

        return .absent
    }

    var forcesLocationAuthorization: Bool {
        switch self {
        case .absent:
            return false
        case .valid, .invalid:
            return true
        }
    }

    private static func parse(
        _ rawValue: String,
        source: String
    ) -> Self {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = trimmed
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

        guard components.count == 2 || components.count == 3 else {
            return invalidOverride(rawValue, source: source)
        }

        guard
            let latitude = Double(components[0]),
            let longitude = Double(components[1]),
            (-90.0 ... 90.0).contains(latitude),
            (-180.0 ... 180.0).contains(longitude)
        else {
            return invalidOverride(rawValue, source: source)
        }

        let horizontalAccuracy: Double
        if components.count == 3 {
            guard let parsedAccuracy = Double(components[2]), parsedAccuracy >= 0 else {
                return invalidOverride(rawValue, source: source)
            }
            horizontalAccuracy = parsedAccuracy
        } else {
            horizontalAccuracy = 15
        }

        return .valid(
            CurrentLocationFix(
                latitude: latitude,
                longitude: longitude,
                horizontalAccuracy: horizontalAccuracy
            )
        )
    }

    private static func invalidOverride(
        _ rawValue: String,
        source: String
    ) -> Self {
        logger.warning(
            "Ignoring invalid demo current location override",
            metadata: [
                "source": .string(source),
                "value": .string(rawValue)
            ]
        )
        return .invalid(rawValue)
    }
}

@MainActor
protocol OneShotLocationManaging: AnyObject {
    var delegate: CLLocationManagerDelegate? { get set }
    var desiredAccuracy: CLLocationAccuracy { get set }
    var pausesLocationUpdatesAutomatically: Bool { get set }
    var authorizationStatus: CLAuthorizationStatus { get }

    func requestAuthorization()
    func requestLocation()
    func stopUpdatingLocation()
}

extension CLLocationManager: OneShotLocationManaging {
    func requestAuthorization() {
        requestAlwaysAuthorization()
    }
}

@MainActor
final class OneShotLocationFixRequester: NSObject, @preconcurrency CLLocationManagerDelegate {
    private static let logger = Logger(label: "OneShotLocationFixRequester")
    private let manager: any OneShotLocationManaging
    private let onContinuationInstalled: (@MainActor @Sendable () -> Void)?
    private let locationServicesEnabled: @MainActor @Sendable () -> Bool
    private var continuation: CheckedContinuation<CurrentLocationFix, Error>?
    private var pendingResult: Result<CurrentLocationFix, Error>?
    private var didResolveContinuation = false
    private var didCleanup = false
    private var didRequestAuthorization = false
    private var didStartUpdatingLocation = false

    init(
        manager: (any OneShotLocationManaging)? = nil,
        onContinuationInstalled: (@MainActor @Sendable () -> Void)? = nil,
        locationServicesEnabled: @escaping @MainActor @Sendable () -> Bool = CLLocationManager.locationServicesEnabled
    ) {
        let manager = manager ?? CLLocationManager()
        self.manager = manager
        self.onContinuationInstalled = onContinuationInstalled
        self.locationServicesEnabled = locationServicesEnabled
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        Self.logger.info(
            "Configured one-shot location manager",
            metadata: [
                "desiredAccuracy": .stringConvertible(kCLLocationAccuracyBest),
                "pausesAutomatically": .stringConvertible(false)
            ]
        )
    }

    static func request(
        manager: (any OneShotLocationManaging)? = nil,
        onContinuationInstalled: (@MainActor @Sendable () -> Void)? = nil,
        locationServicesEnabled: @escaping @MainActor @Sendable () -> Bool = CLLocationManager.locationServicesEnabled
    ) async throws -> CurrentLocationFix {
        let requester = OneShotLocationFixRequester(
            manager: manager,
            onContinuationInstalled: onContinuationInstalled,
            locationServicesEnabled: locationServicesEnabled
        )
        return try await requester.start()
    }

    func start() async throws -> CurrentLocationFix {
        try Task.checkCancellation()
        let retainedSelf = self
        Self.logger.info("Starting one-shot location fix request")
        let fix = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                retainedSelf.continuation = continuation
                Self.logger.info("Installed one-shot location continuation")
                retainedSelf.onContinuationInstalled?()
                if let pendingResult = retainedSelf.pendingResult {
                    Self.logger.info("Resolving one-shot location from pending result")
                    retainedSelf.finish(pendingResult)
                    return
                }
                if Task.isCancelled {
                    Self.logger.warning("One-shot location task was already cancelled before requestLocation")
                    retainedSelf.finish(.failure(CancellationError()))
                    return
                }
                retainedSelf.startLocationFlowIfPossible()
            }
        } onCancel: {
            Task { @MainActor in
                Self.logger.warning("Cancelling one-shot location request")
                retainedSelf.finish(.failure(CancellationError()))
            }
        }
        _ = retainedSelf
        return fix
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Self.logger.info(
            "CLLocationManager authorization changed",
            metadata: [
                "authorizationStatus": .string(String(describing: manager.authorizationStatus))
            ]
        )
        startLocationFlowIfPossible()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Self.logger.info(
            "Received CLLocationManager location update",
            metadata: [
                "locationCount": .stringConvertible(locations.count)
            ]
        )
        guard let location = locations.last else {
            Self.logger.warning("CLLocationManager update arrived without locations")
            return
        }

        Self.logger.info(
            "Resolved one-shot location fix",
            metadata: [
                "latitude": .stringConvertible(location.coordinate.latitude),
                "longitude": .stringConvertible(location.coordinate.longitude),
                "horizontalAccuracy": .stringConvertible(location.horizontalAccuracy)
            ]
        )
        finish(
            .success(
                CurrentLocationFix(
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    horizontalAccuracy: location.horizontalAccuracy
                )
            )
        )
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let error = error as? CLError, error.code == .locationUnknown {
            Self.logger.warning("CLLocationManager reported locationUnknown for one-shot request")
            finish(.failure(error))
            return
        }
        Self.logger.error(
            "CLLocationManager failed one-shot location request",
            metadata: [
                "error": .string(error.localizedDescription)
            ]
        )
        finish(.failure(error))
    }

    private func finish(_ result: Result<CurrentLocationFix, Error>) {
        guard !didResolveContinuation else {
            Self.logger.debug("Ignoring duplicate one-shot location finish call")
            return
        }

        guard let continuation else {
            guard pendingResult == nil else {
                Self.logger.debug("Ignoring duplicate pending one-shot location result")
                return
            }
            Self.logger.info("Storing pending one-shot location result before continuation is ready")
            pendingResult = result
            cleanup()
            return
        }

        didResolveContinuation = true
        self.continuation = nil
        let resolvedResult = pendingResult ?? result
        pendingResult = nil
        Self.logger.info("Finishing one-shot location request")
        cleanup()

        switch resolvedResult {
        case let .success(fix):
            continuation.resume(returning: fix)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private func startLocationFlowIfPossible() {
        guard !didResolveContinuation else {
            Self.logger.debug("Ignoring location flow start after resolution")
            return
        }

        guard locationServicesEnabled() else {
            Self.logger.warning("Location services are disabled")
            finish(.failure(CLError(.locationUnknown)))
            return
        }

        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !didStartUpdatingLocation else {
                Self.logger.debug("One-shot location request already started")
                return
            }
            didStartUpdatingLocation = true
            Self.logger.info("Requesting CLLocationManager one-shot location")
            manager.requestLocation()

        case .notDetermined:
            guard !didRequestAuthorization else {
                Self.logger.info("Waiting for location authorization decision")
                return
            }
            didRequestAuthorization = true
            Self.logger.info("Requesting location authorization for one-shot fix")
            manager.requestAuthorization()

        case .denied, .restricted:
            Self.logger.warning(
                "Location authorization denied for one-shot fix",
                metadata: [
                    "authorizationStatus": .string(String(describing: manager.authorizationStatus))
                ]
            )
            finish(.failure(CLError(.denied)))

        @unknown default:
            Self.logger.warning("Unknown location authorization status encountered")
            finish(.failure(CLError(.denied)))
        }
    }

    private func cleanup() {
        guard !didCleanup else {
            Self.logger.debug("Ignoring duplicate one-shot location cleanup")
            return
        }
        didCleanup = true
        Self.logger.info("Cleaning up one-shot location request")
        manager.stopUpdatingLocation()
        manager.delegate = nil
    }
}
