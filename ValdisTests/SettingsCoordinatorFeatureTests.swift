import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class SettingsCoordinatorFeatureTests: XCTestCase {
    func testSetFirstLaunchSuccess() async {
        let instanceId = UUID()
        let expectedSnapshot = SettingsSnapshot(
            isFirstLaunch: false,
            isInitialSetupComplete: true,
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: 4567
        )

        let store = TestStore(initialState: SettingsCoordinatorFeature.State()) {
            SettingsCoordinatorFeature()
        } withDependencies: {
            $0.settingsClient.setFirstLaunch = { intent in
                XCTAssertEqual(intent.instanceId, instanceId)
                XCTAssertFalse(intent.isFirstLaunch)
                return expectedSnapshot
            }
        }

        await store.send(.setFirstLaunchRequested(.init(instanceId: instanceId, isFirstLaunch: false))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))
        await store.receive(.setFirstLaunchResponse(instanceId, .success(expectedSnapshot))) {
            $0.progressByInstance[instanceId] = false
            $0.snapshotsByInstance[instanceId] = expectedSnapshot
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
        await store.receive(.delegate(.snapshotUpdated(.init(instanceId: instanceId, snapshot: expectedSnapshot))))
    }

    func testSetFirstLaunchFailure() async {
        enum TestError: Error { case failed }

        let instanceId = UUID()

        let store = TestStore(initialState: SettingsCoordinatorFeature.State()) {
            SettingsCoordinatorFeature()
        } withDependencies: {
            $0.settingsClient.setFirstLaunch = { _ in throw TestError.failed }
        }

        await store.send(.setFirstLaunchRequested(.init(instanceId: instanceId, isFirstLaunch: true))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))
        let expectedError = CoordinatorErrorEvent(instanceId: instanceId, message: String(describing: TestError.failed))

        await store.receive(.setFirstLaunchResponse(instanceId, .failure(expectedError))) {
            $0.progressByInstance[instanceId] = false
            $0.errorsByInstance[instanceId] = expectedError
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
        await store.receive(.delegate(.failed(expectedError)))
    }

    func testSetInitialSetupCompleteSuccess() async {
        let instanceId = UUID()
        let expectedSnapshot = SettingsSnapshot(
            isFirstLaunch: false,
            isInitialSetupComplete: true,
            isLocalRealtimeServerEnabled: false,
            realtimeLocalServerPort: 5000
        )

        let store = TestStore(initialState: SettingsCoordinatorFeature.State()) {
            SettingsCoordinatorFeature()
        } withDependencies: {
            $0.settingsClient.setInitialSetupComplete = { intent in
                XCTAssertEqual(intent.instanceId, instanceId)
                XCTAssertTrue(intent.isInitialSetupComplete)
                return expectedSnapshot
            }
        }

        await store.send(.setInitialSetupCompleteRequested(.init(instanceId: instanceId, isInitialSetupComplete: true))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))
        await store.receive(.setInitialSetupCompleteResponse(instanceId, .success(expectedSnapshot))) {
            $0.progressByInstance[instanceId] = false
            $0.snapshotsByInstance[instanceId] = expectedSnapshot
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
        await store.receive(.delegate(.snapshotUpdated(.init(instanceId: instanceId, snapshot: expectedSnapshot))))
    }
}
