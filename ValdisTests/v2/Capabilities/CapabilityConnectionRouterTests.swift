import XCTest
@testable import Valdis

final class CapabilityConnectionRouterTests: XCTestCase {
    func testRoutesOnDevice() throws {
        var invoked = false
        let router = CapabilityConnectionRouter<Void>(
            onDevice: {
                invoked = true
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .onDevice)
        XCTAssertTrue(invoked)
    }

    func testRoutesHttp() throws {
        var invoked = false
        let router = CapabilityConnectionRouter<Void>(
            http: {
                invoked = true
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .http)
        XCTAssertTrue(invoked)
    }

    func testRoutesServerBacked() throws {
        var invoked = false
        let router = CapabilityConnectionRouter<Void>(
            serverBacked: {
                invoked = true
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .serverBacked)
        XCTAssertTrue(invoked)
    }

    func testUnsupportedCombinationThrowsAndLogs() {
        var logged: (StorageKind, ConnectionType)?
        let router = CapabilityConnectionRouter<Void>(
            logUnsupportedCombination: { storage, connection in
                logged = (storage, connection)
            }
        )

        XCTAssertThrowsError(
            try router.route(storageKind: .remote, connectionType: .serverBacked)
        ) { error in
            XCTAssertEqual(
                error as? ProviderError,
                .unsupportedCombination(.remote, .serverBacked)
            )
        }

        XCTAssertEqual(logged?.0, .remote)
        XCTAssertEqual(logged?.1, .serverBacked)
    }
}
