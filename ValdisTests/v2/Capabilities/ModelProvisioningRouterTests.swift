import XCTest
import Foundation
@testable import Valdis

final class ModelProvisioningRouterTests: XCTestCase {
    func testRoutesDownloadForAppSupport() throws {
        let provisioning = StubProvisioning()
        let router = ModelProvisioningRouter(capability: provisioning)
        _ = try router.route(
            ModelProvisioningRequest(modelID: "model"),
            storageKind: .appSupport,
            connectionType: .http
        )
        XCTAssertTrue(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.ensureCalled)
        XCTAssertFalse(provisioning.pullCalled)
    }

    func testRoutesEnsureForSystem() throws {
        let provisioning = StubProvisioning()
        let router = ModelProvisioningRouter(capability: provisioning)
        _ = try router.route(
            ModelProvisioningRequest(modelID: "model"),
            storageKind: .system,
            connectionType: .http
        )
        XCTAssertTrue(provisioning.ensureCalled)
        XCTAssertFalse(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.pullCalled)
    }

    func testRoutesPullForProviderLocal() throws {
        let provisioning = StubProvisioning()
        let router = ModelProvisioningRouter(capability: provisioning)
        _ = try router.route(
            ModelProvisioningRequest(modelID: "model"),
            storageKind: .providerLocal,
            connectionType: .http
        )
        XCTAssertTrue(provisioning.pullCalled)
        XCTAssertFalse(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.ensureCalled)
    }

    func testUnsupportedCombinationThrowsAndLogs() {
        let provisioning = StubProvisioning()
        let logged = LockedBox<(StorageKind, ConnectionType)?>(nil)
        let router = ModelProvisioningRouter(
            capability: provisioning,
            logUnsupportedCombination: { storage, connection in
                logged.set((storage, connection))
            }
        )

        XCTAssertThrowsError(
            try router.route(
                ModelProvisioningRequest(modelID: "model"),
                storageKind: .bundled,
                connectionType: .serverBacked
            )
        ) { error in
            XCTAssertEqual(
                error as? ProviderError,
                .unsupportedCombination(.bundled, .serverBacked)
            )
        }

        XCTAssertEqual(logged.get()?.0, .bundled)
        XCTAssertEqual(logged.get()?.1, .serverBacked)
        XCTAssertFalse(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.ensureCalled)
        XCTAssertFalse(provisioning.pullCalled)
    }
}

private final class StubProvisioning: ModelProvisioning {
    private let downloadCalledBox = LockedBox(false)
    private let ensureCalledBox = LockedBox(false)
    private let pullCalledBox = LockedBox(false)

    var downloadCalled: Bool { downloadCalledBox.get() }
    var ensureCalled: Bool { ensureCalledBox.get() }
    var pullCalled: Bool { pullCalledBox.get() }

    func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        downloadCalledBox.set(true)
        return .empty()
    }

    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        ensureCalledBox.set(true)
        return .empty()
    }

    func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        pullCalledBox.set(true)
        return .empty()
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        let v = value
        lock.unlock()
        return v
    }
}

private extension AsyncStream where Element == ProvisionEvent {
    static func empty() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
