import XCTest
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
        var logged: (StorageKind, ConnectionType)?
        let router = ModelProvisioningRouter(
            capability: provisioning,
            logUnsupportedCombination: { storage, connection in
                logged = (storage, connection)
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

        XCTAssertEqual(logged?.0, .bundled)
        XCTAssertEqual(logged?.1, .serverBacked)
        XCTAssertFalse(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.ensureCalled)
        XCTAssertFalse(provisioning.pullCalled)
    }
}

private final class StubProvisioning: ModelProvisioning {
    var downloadCalled = false
    var ensureCalled = false
    var pullCalled = false

    func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        downloadCalled = true
        return .empty()
    }

    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        ensureCalled = true
        return .empty()
    }

    func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
        pullCalled = true
        return .empty()
    }
}

private extension AsyncStream where Element == ProvisionEvent {
    static func empty() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
