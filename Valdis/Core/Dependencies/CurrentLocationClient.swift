import CoreLocation
import Dependencies
import Foundation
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
    static let unimplemented = Self(
        requestOneShotFix: {
            XCTFail("CurrentLocationClient.requestOneShotFix is unimplemented")
            throw CancellationError()
        }
    )

    static let live = Self(
        requestOneShotFix: {
            try await OneShotLocationFixRequester.request()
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

@MainActor
protocol OneShotLocationManaging: AnyObject {
    var delegate: CLLocationManagerDelegate? { get set }
    var desiredAccuracy: CLLocationAccuracy { get set }

    func requestLocation()
    func stopUpdatingLocation()
}

extension CLLocationManager: OneShotLocationManaging {}

@MainActor
final class OneShotLocationFixRequester: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager: any OneShotLocationManaging
    private let onContinuationInstalled: (@MainActor @Sendable () -> Void)?
    private var continuation: CheckedContinuation<CurrentLocationFix, Error>?
    private var pendingResult: Result<CurrentLocationFix, Error>?
    private var didResolveContinuation = false
    private var didCleanup = false

    init(
        manager: any OneShotLocationManaging = CLLocationManager(),
        onContinuationInstalled: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.manager = manager
        self.onContinuationInstalled = onContinuationInstalled
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    static func request(
        manager: any OneShotLocationManaging = CLLocationManager(),
        onContinuationInstalled: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> CurrentLocationFix {
        let requester = OneShotLocationFixRequester(
            manager: manager,
            onContinuationInstalled: onContinuationInstalled
        )
        return try await requester.start()
    }

    func start() async throws -> CurrentLocationFix {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                onContinuationInstalled?()
                if let pendingResult {
                    finish(pendingResult)
                    return
                }
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                manager.requestLocation()
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            return
        }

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
            return
        }
        finish(.failure(error))
    }

    private func finish(_ result: Result<CurrentLocationFix, Error>) {
        guard !didResolveContinuation else {
            return
        }

        guard let continuation else {
            guard pendingResult == nil else {
                return
            }
            pendingResult = result
            cleanup()
            return
        }

        didResolveContinuation = true
        self.continuation = nil
        let resolvedResult = pendingResult ?? result
        pendingResult = nil
        cleanup()

        switch resolvedResult {
        case let .success(fix):
            continuation.resume(returning: fix)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private func cleanup() {
        guard !didCleanup else {
            return
        }
        didCleanup = true
        manager.stopUpdatingLocation()
        manager.delegate = nil
    }
}
