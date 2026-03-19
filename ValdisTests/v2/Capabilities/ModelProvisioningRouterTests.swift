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
        let logged = LockedValue<(StorageKind, ConnectionType)?>(nil)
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
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .provider(.misconfigured))
            XCTAssertEqual(appError?.details?.entries["provider_error"], "unsupported_combination")
            XCTAssertEqual(appError?.details?.entries["storage_kind"], StorageKind.bundled.rawValue)
            XCTAssertEqual(appError?.details?.entries["connection_type"], ConnectionType.serverBacked.rawValue)
        }

        XCTAssertEqual(logged.get()?.0, .bundled)
        XCTAssertEqual(logged.get()?.1, .serverBacked)
        XCTAssertFalse(provisioning.downloadCalled)
        XCTAssertFalse(provisioning.ensureCalled)
        XCTAssertFalse(provisioning.pullCalled)
    }
}

private final class StubProvisioning: ModelProvisioning {
    private let downloadCalledBox = LockedValue(false)
    private let ensureCalledBox = LockedValue(false)
    private let pullCalledBox = LockedValue(false)

    var downloadCalled: Bool { downloadCalledBox.get() }
    var ensureCalled: Bool { ensureCalledBox.get() }
    var pullCalled: Bool { pullCalledBox.get() }

    func downloadModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        downloadCalledBox.set(true)
        return .empty()
    }

    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        ensureCalledBox.set(true)
        return .empty()
    }

    func pullModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
        pullCalledBox.set(true)
        return .empty()
    }
}

private extension ModelProvisioningHandle {
    static func empty() -> ModelProvisioningHandle {
        let stream = AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
        return ModelProvisioningHandle(
            stream: stream,
            cancel: {}
        )
    }
}
