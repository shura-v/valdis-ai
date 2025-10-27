@testable import Valdis
import XCTest

final class TransportFactoryTests: XCTestCase {
    func testServerBackedRemoteResolvesWebSocketTransport() async throws {
        let factory = TransportFactory(
            serverBackedRemote: { _ in TestWebSocketConnection(label: "remote") }
        )

        let descriptor = Self.makeDescriptor(storageKind: .remote, connectionType: .serverBacked)
        let connection = try factory.makeTransport(descriptor: descriptor, connectionType: .serverBacked)
        guard let webSocket = connection as? TestWebSocketConnection else {
            XCTFail("Expected TestWebSocketConnection")
            return
        }

        XCTAssertEqual(webSocket.label, "remote")
    }

    func testServerBackedOnDeviceFallsBackToDedicatedBuilder() async throws {
        let factory = TransportFactory(
            serverBackedRemote: { _ in TestWebSocketConnection(label: "remote") },
            serverBackedOnDevice: { _ in TestWebSocketConnection(label: "local") }
        )

        let descriptor = Self.makeDescriptor(storageKind: .appSupport, connectionType: .serverBacked)
        let connection = try factory.makeTransport(descriptor: descriptor, connectionType: .serverBacked)
        guard let webSocket = connection as? TestWebSocketConnection else {
            XCTFail("Expected TestWebSocketConnection")
            return
        }

        XCTAssertEqual(webSocket.label, "local")
    }

    func testHttpRoutesToRestConnection() async throws {
        let factory = TransportFactory(
            http: { _ in TestRestConnection(label: "http") }
        )

        let descriptor = Self.makeDescriptor(storageKind: .remote, connectionType: .http)
        let connection = try factory.makeTransport(descriptor: descriptor, connectionType: .http)
        guard let rest = connection as? TestRestConnection else {
            XCTFail("Expected TestRestConnection")
            return
        }

        XCTAssertEqual(rest.label, "http")
    }

    func testOnDeviceRoutesToLocalExecutor() async throws {
        let factory = TransportFactory(
            onDevice: { _ in TestLocalExecutor(label: "executor") }
        )

        let descriptor = Self.makeDescriptor(storageKind: .appSupport, connectionType: .onDevice)
        let connection = try factory.makeTransport(descriptor: descriptor, connectionType: .onDevice)
        guard let local = connection as? TestLocalExecutor else {
            XCTFail("Expected TestLocalExecutor")
            return
        }

        XCTAssertEqual(local.label, "executor")
    }

    func testUnsupportedCombinationLogsAndThrows() async {
        let expectation = expectation(description: "logged")
        let factory = TransportFactory(logUnsupportedCombination: { _, _ in expectation.fulfill() })

        do {
            let descriptor = Self.makeDescriptor(storageKind: .remote, connectionType: .serverBacked)
            _ = try factory.makeTransport(descriptor: descriptor, connectionType: .serverBacked)
            XCTFail("Expected error")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedCombination(.remote, .serverBacked))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await fulfillment(of: [expectation], timeout: 0.1)
    }
}

private extension TransportFactoryTests {
    static func makeDescriptor(
        storageKind: StorageKind,
        connectionType: ConnectionType
    ) -> ProviderDescriptor {
        ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            storageKind: storageKind,
            connectionType: connectionType
        )
    }
}

private final class TestWebSocketConnection: WebSocketConnection {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventPair = eventStream.stream
        eventContinuation = eventStream.continuation
        let provisioningStream = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningPair = provisioningStream.stream
        provisioningContinuation = provisioningStream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        // no-op
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventPair
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningPair
    }

    func cancel(id: TransportCancellation) {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}

private final class TestRestConnection: RestConnection {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventPair = eventStream.stream
        eventContinuation = eventStream.continuation
        let provisioningStream = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningPair = provisioningStream.stream
        provisioningContinuation = provisioningStream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        guard case let .rest(restCommand) = command.payload else {
            throw TransportError.invalidCommandContext(expected: "rest")
        }
        if let event = try await execute(restCommand) {
            eventContinuation.yield(event)
        }
    }

    func execute(_ command: RestCommand) async throws -> ServerBackedSessionEvent? {
        _ = command
        return .connected
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventPair
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningPair
    }

    func cancel(id: TransportCancellation) {
        _ = id
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}

private final class TestLocalExecutor: LocalExecutor {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<ServerBackedSessionEvent>
    private let eventContinuation: AsyncStream<ServerBackedSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: ServerBackedSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventPair = eventStream.stream
        eventContinuation = eventStream.continuation
        let provisioningStream = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningPair = provisioningStream.stream
        provisioningContinuation = provisioningStream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        guard case let .envelope(event) = command.payload else {
            throw TransportError.invalidCommandContext(expected: "envelope")
        }
        eventContinuation.yield(.message(event))
    }

    func events() -> AsyncStream<ServerBackedSessionEvent> {
        eventPair
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningPair
    }

    func cancel(id: TransportCancellation) {
        _ = id
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}
