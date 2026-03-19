import XCTest
@testable import Valdis

@MainActor
final class CapabilityConnectionRouterTests: XCTestCase {
    func testRoutesOnDevice() throws {
        let expectation = expectation(description: "onDevice invoked")
        let router = CapabilityConnectionRouter<Void>(
            onDevice: {
                expectation.fulfill()
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .onDevice)
        wait(for: [expectation], timeout: 1.0)
    }

    func testRoutesHttp() throws {
        let expectation = expectation(description: "http invoked")
        let router = CapabilityConnectionRouter<Void>(
            http: {
                expectation.fulfill()
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .http)
        wait(for: [expectation], timeout: 1.0)
    }

    func testRoutesServerBacked() throws {
        let expectation = expectation(description: "serverBacked invoked")
        let router = CapabilityConnectionRouter<Void>(
            serverBacked: {
                expectation.fulfill()
            }
        )

        try router.route(storageKind: .appSupport, connectionType: .serverBacked)
        wait(for: [expectation], timeout: 1.0)
    }

    func testUnsupportedCombinationThrowsAndLogs() {
        actor LogBox {
            private(set) var value: (StorageKind, ConnectionType)?
            func set(_ newValue: (StorageKind, ConnectionType)) {
                value = newValue
            }
        }

        let logBox = LogBox()
        let router = CapabilityConnectionRouter<Void>(
            logUnsupportedCombination: { storage, connection in
                // Avoid mutating a captured local `var` from a @Sendable context by hopping to an actor
                Task { await logBox.set((storage, connection)) }
            }
        )

        XCTAssertThrowsError(
            try router.route(storageKind: .remote, connectionType: .serverBacked)
        ) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .provider(.misconfigured))
            XCTAssertEqual(appError?.details?.entries["provider_error"], "unsupported_combination")
            XCTAssertEqual(appError?.details?.entries["storage_kind"], StorageKind.remote.rawValue)
            XCTAssertEqual(appError?.details?.entries["connection_type"], ConnectionType.serverBacked.rawValue)
        }

        // Wait briefly for the log to be recorded if the closure is invoked asynchronously
        let expectation = XCTestExpectation(description: "log captured")
        Task {
            // Poll the actor a few times within a short window
            for _ in 0..<10 {
                if let value = await logBox.value {
                    XCTAssertEqual(value.0, .remote)
                    XCTAssertEqual(value.1, .serverBacked)
                    expectation.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 20_000_000) // 20ms
            }
            // If not fulfilled, still assert to fail the test clearly
            let value = await logBox.value
            XCTAssertEqual(value?.0, .remote)
            XCTAssertEqual(value?.1, .serverBacked)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1.0)
    }
}
