import CoreLocation
import XCTest
@testable import Valdis

@MainActor
final class CurrentLocationClientTests: XCTestCase {
    func testDemoLocationOverridePrefersLaunchArgumentAndParsesAccuracy() throws {
        let resolved = DemoCurrentLocationOverride.resolve(
            arguments: ["Valdis", "--demo-location=-33.8568,151.2153,42"]
        )
        guard case let .valid(override) = resolved else {
            return XCTFail("Expected valid demo location override, got \(resolved)")
        }

        XCTAssertEqual(override.latitude, -33.8568, accuracy: 0.000001)
        XCTAssertEqual(override.longitude, 151.2153, accuracy: 0.000001)
        XCTAssertEqual(override.horizontalAccuracy, 42, accuracy: 0.000001)
    }

    func testDemoLocationOverrideUsesDefaultAccuracyWhenOmitted() throws {
        let resolved = DemoCurrentLocationOverride.resolve(
            arguments: ["Valdis", "--demo-location=-16.5004,-151.7415"]
        )
        guard case let .valid(override) = resolved else {
            return XCTFail("Expected valid demo location override, got \(resolved)")
        }

        XCTAssertEqual(override.latitude, -16.5004, accuracy: 0.000001)
        XCTAssertEqual(override.longitude, -151.7415, accuracy: 0.000001)
        XCTAssertEqual(override.horizontalAccuracy, 15, accuracy: 0.000001)
    }

    func testDemoLocationOverrideForcesLocationAvailabilityWhenPresent() {
        XCTAssertTrue(
            DemoCurrentLocationOverride.resolve(
                arguments: ["Valdis", "--demo-location=-16.5004,-151.7415"]
            ).forcesLocationAuthorization
        )
        XCTAssertTrue(
            DemoCurrentLocationOverride.resolve(
                arguments: ["Valdis", "--demo-location=beach-mode"]
            ).forcesLocationAuthorization
        )
        XCTAssertFalse(
            DemoCurrentLocationOverride.resolve(arguments: ["Valdis"]).forcesLocationAuthorization
        )
    }

    func testDemoLocationOverrideRejectsInvalidValues() {
        XCTAssertEqual(
            DemoCurrentLocationOverride.resolve(
                arguments: ["Valdis", "--demo-location=91,10"]
            ),
            .invalid("91,10")
        )
        XCTAssertEqual(
            DemoCurrentLocationOverride.resolve(
                arguments: ["Valdis", "--demo-location=beach-mode"]
            ),
            .invalid("beach-mode")
        )
    }

    func testLiveCurrentLocationClientRejectsInvalidDemoOverrideWithoutFallingBackToGPS() async throws {
        do {
            _ = try await CurrentLocationClient.liveRequestOneShotFix(
                arguments: ["Valdis", "--demo-location=beach-mode"]
            )
            XCTFail("Expected invalid demo override to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .location(.unavailable))
            XCTAssertEqual(error.details?.entries["reason"], "demo_location_override_invalid")
            XCTAssertEqual(error.details?.entries["demo_location_override"], "beach-mode")
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }
    }

    func testRequestFailsWhenLocationUnknownIsReported() async throws {
        let manager = MockOneShotLocationManager()
        let recorder = LocationRequestResultRecorder()
        let task = Task {
            do {
                let fix = try await OneShotLocationFixRequester.request(
                    manager: manager,
                    locationServicesEnabled: { true }
                )
                await recorder.recordSuccess(fix)
            } catch {
                await recorder.recordFailure(error)
            }
        }

        try await waitForCondition(timeout: 1) {
            manager.requestLocationCallCount == 1
        }

        manager.emitFailure(CLError(.locationUnknown))

        await task.value
        let recordedResult = await recorder.snapshot()
        let result = try XCTUnwrap(recordedResult)
        guard case let .failure(error) = result else {
            return XCTFail("Expected locationUnknown failure, got \(result)")
        }
        let clError = try XCTUnwrap(error as? CLError)
        XCTAssertEqual(clError.code, .locationUnknown)
        XCTAssertFalse(manager.pausesLocationUpdatesAutomatically)
    }

    func testCancellationBeforeRequestLocationSkipsStartingLocationRequest() async {
        let manager = MockOneShotLocationManager()
        var task: Task<Void, Never>?

        task = Task {
            do {
                _ = try await OneShotLocationFixRequester.request(
                    manager: manager,
                    onContinuationInstalled: {
                        task?.cancel()
                    },
                    locationServicesEnabled: { true }
                )
                XCTFail("Expected cancellation")
            } catch is CancellationError {
            } catch {
                XCTFail("Expected CancellationError, got \(error)")
            }
        }

        await task?.value
        XCTAssertEqual(manager.requestLocationCallCount, 0)
        XCTAssertEqual(manager.stopUpdatingLocationCallCount, 1)
    }

    func testNotDeterminedRequestsAuthorizationBeforeStartingLocationUpdates() async throws {
        let manager = MockOneShotLocationManager()
        manager.authorizationStatus = .notDetermined
        let recorder = LocationRequestResultRecorder()

        let task = Task {
            do {
                let fix = try await OneShotLocationFixRequester.request(
                    manager: manager,
                    locationServicesEnabled: { true }
                )
                await recorder.recordSuccess(fix)
            } catch {
                await recorder.recordFailure(error)
            }
        }

        try await waitForCondition(timeout: 1) {
            manager.requestAuthorizationCallCount == 1
        }
        XCTAssertEqual(manager.requestLocationCallCount, 0)

        manager.authorizationStatus = .authorizedAlways
        manager.emitAuthorizationChanged()

        try await waitForCondition(timeout: 1) {
            manager.requestLocationCallCount == 1
        }

        manager.emitLocation(
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 55.751244, longitude: 37.618423),
                altitude: 0,
                horizontalAccuracy: 24,
                verticalAccuracy: 10,
                course: 0,
                speed: 0,
                timestamp: Date()
            )
        )

        await task.value
        let recordedResult = await recorder.snapshot()
        let result = try XCTUnwrap(recordedResult)
        guard case let .success(fix) = result else {
            return XCTFail("Expected successful location fix, got \(result)")
        }
        XCTAssertEqual(fix.latitude, 55.751244, accuracy: 0.000001)
    }

    func testDeniedAuthorizationFailsWithoutStartingLocationUpdates() async throws {
        let manager = MockOneShotLocationManager()
        manager.authorizationStatus = .denied

        do {
            _ = try await OneShotLocationFixRequester.request(
                manager: manager,
                locationServicesEnabled: { true }
            )
            XCTFail("Expected denied authorization to fail")
        } catch let error as CLError {
            XCTAssertEqual(error.code, .denied)
        } catch {
            XCTFail("Expected CLError.denied, got \(error)")
        }

        XCTAssertEqual(manager.requestAuthorizationCallCount, 0)
        XCTAssertEqual(manager.requestLocationCallCount, 0)
        XCTAssertEqual(manager.stopUpdatingLocationCallCount, 1)
    }

    func testLocationServicesDisabledFailsWithoutRequestingAuthorization() async throws {
        let manager = MockOneShotLocationManager()
        manager.authorizationStatus = .authorizedAlways

        do {
            _ = try await OneShotLocationFixRequester.request(
                manager: manager,
                locationServicesEnabled: { false }
            )
            XCTFail("Expected disabled location services to fail")
        } catch let error as CLError {
            XCTAssertEqual(error.code, .locationUnknown)
        } catch {
            XCTFail("Expected CLError.locationUnknown, got \(error)")
        }

        XCTAssertEqual(manager.requestAuthorizationCallCount, 0)
        XCTAssertEqual(manager.requestLocationCallCount, 0)
        XCTAssertEqual(manager.stopUpdatingLocationCallCount, 1)
    }
}

@MainActor
private final class MockOneShotLocationManager: OneShotLocationManaging {
    var delegate: CLLocationManagerDelegate?
    var desiredAccuracy: CLLocationAccuracy = 0
    var pausesLocationUpdatesAutomatically = true
    var authorizationStatus: CLAuthorizationStatus = .authorizedAlways
    var requestAuthorizationCallCount = 0
    var requestLocationCallCount = 0
    var stopUpdatingLocationCallCount = 0

    private let callbackManager = CLLocationManager()

    func requestAuthorization() {
        requestAuthorizationCallCount += 1
    }

    func requestLocation() {
        requestLocationCallCount += 1
    }

    func stopUpdatingLocation() {
        stopUpdatingLocationCallCount += 1
    }

    func emitFailure(_ error: Error) {
        delegate?.locationManager?(callbackManager, didFailWithError: error)
    }

    func emitAuthorizationChanged() {
        delegate?.locationManagerDidChangeAuthorization?(callbackManager)
    }

    func emitLocation(_ location: CLLocation) {
        delegate?.locationManager?(callbackManager, didUpdateLocations: [location])
    }
}

private actor LocationRequestResultRecorder {
    private var result: Result<CurrentLocationFix, Error>?

    func recordSuccess(_ fix: CurrentLocationFix) {
        result = .success(fix)
    }

    func recordFailure(_ error: Error) {
        result = .failure(error)
    }

    func snapshot() -> Result<CurrentLocationFix, Error>? {
        result
    }
}

private func waitForCondition(
    timeout seconds: Double,
    pollInterval: Duration = .milliseconds(20),
    condition: @escaping @MainActor @Sendable () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
        if await MainActor.run(body: condition) {
            return
        }
        try await Task.sleep(for: pollInterval)
    }
    XCTFail("Condition was not satisfied before timeout")
}
