import XCTest
@testable import Valdis

final class HistoryProviderFactoryTests: XCTestCase {
    func testMakeThrowsWhenLocalServerEnabled() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let realtime = ChatRealtimeClient(
            connectionState: { .connected },
            connect: { _ in },
            disconnect: {},
            send: { _ in },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { _, _, _, _ in
                XCTFail("emitWithAck should not be called when local server is enabled")
                struct Unexpected: Error {}
                throw Unexpected()
            }
        )

        let factory = HistoryProviderFactory.live(
            storageClient: storageClient,
            chatRealtime: realtime,
            sessionPolicy: SessionPolicy(requestTimeout: .seconds(5)),
            uuid: .live,
            dispatcher: nil,
            isLocalRealtimeServerEnabled: { true }
        )

        await XCTAssertThrowsErrorAsync(
            try await factory.make(UUID(), ProviderDescriptor(id: UUID(), kind: .serverBacked))
        ) { error in
            guard case HistoryProviderFactoryError.localRealtimeServerActive = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testMakeReturnsServerBackedProviderWhenLocalServerDisabled() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)
        let realtime = ChatRealtimeClient(
            connectionState: { .connected },
            connect: { _ in },
            disconnect: {},
            send: { _ in },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            opened: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            closed: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            waitUntilConnected: { _ in true },
            emitWithAck: { request, _, _, _ in request }
        )

        let factory = HistoryProviderFactory.live(
            storageClient: storageClient,
            chatRealtime: realtime,
            sessionPolicy: SessionPolicy(requestTimeout: .seconds(5)),
            uuid: .live,
            dispatcher: nil,
            isLocalRealtimeServerEnabled: { false }
        )

        let provider = try await factory.make(UUID(), ProviderDescriptor(id: UUID(), kind: .serverBacked))
        XCTAssertTrue(provider is ServerBackedHistoryProvider)
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Expected expression to throw, but it completed successfully")
    } catch {
        errorHandler(error)
    }
}
