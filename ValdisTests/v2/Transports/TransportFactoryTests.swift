@testable import Valdis
import XCTest

final class TransportFactoryTests: XCTestCase {
    func testServerBackedRemoteResolvesWebSocketTransport() async throws {
        let factory = TransportFactory(
            serverBackedRemote: { _ in TestWebSocketConnection(label: "remote") }
        )

        let snapshot = Self.makeSnapshot(kind: .serverBacked)
        let connection = try factory.makeTransport(snapshot: snapshot, connectionType: .serverBacked)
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

        let snapshot = Self.makeSnapshot(kind: .whisper)
        let connection = try factory.makeTransport(snapshot: snapshot, connectionType: .serverBacked)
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

        let snapshot = Self.makeSnapshot(kind: .serverBacked)
        let connection = try factory.makeTransport(snapshot: snapshot, connectionType: .http)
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

        let snapshot = Self.makeSnapshot(kind: .whisper)
        let connection = try factory.makeTransport(snapshot: snapshot, connectionType: .onDevice)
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
            let snapshot = Self.makeSnapshot(kind: .serverBacked)
            _ = try factory.makeTransport(snapshot: snapshot, connectionType: .serverBacked)
            XCTFail("Expected error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.misconfigured))
            XCTAssertEqual(error.details?.entries["provider_error"], "unsupported_combination")
            XCTAssertEqual(error.details?.entries["storage_kind"], StorageKind.remote.rawValue)
            XCTAssertEqual(error.details?.entries["connection_type"], ConnectionType.serverBacked.rawValue)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await fulfillment(of: [expectation], timeout: 0.1)
    }
}

private extension TransportFactoryTests {
    static func makeSnapshot(
        kind: ProviderKind,
        baseURL: String = "http://localhost"
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: kind,
            label: "\(kind.rawValue.capitalized) Provider",
            baseURL: baseURL
        )
    }
}

private final class TestWebSocketConnection: WebSocketConnection {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: RealtimeSessionEvent.self,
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

    func events() -> AsyncStream<RealtimeSessionEvent> {
        eventPair
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningPair
    }

    func cancel(id: TransportCancellation) {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }

    func shutdown() async {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}

private final class TestRestConnection: RestConnection {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: RealtimeSessionEvent.self,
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
            throw AppError(
                code: .realtime(.protocolMismatch),
                details: AppErrorDetails([
                    "transport_error": "invalid_command_context",
                    "expected_command_context": "rest"
                ])
            )
        }
        if let event = try await execute(restCommand) {
            eventContinuation.yield(event)
        }
    }

    func execute(_ command: RestCommand) async throws -> RealtimeSessionEvent? {
        _ = command
        return .connected
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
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

    func shutdown() async {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}

private final class TestLocalExecutor: LocalExecutor {
    let label: String
    let policy: SessionPolicy

    private let eventPair: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningPair: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init(label: String, policy: SessionPolicy = SessionPolicy()) {
        self.label = label
        self.policy = policy
        let eventStream = AsyncStream.makeStream(
            of: RealtimeSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )
        eventPair = eventStream.stream
        eventContinuation = eventStream.continuation
        let provisioningStream = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningPair = provisioningStream.stream
        provisioningContinuation = provisioningStream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        guard case let .realtime(envelope) = command.payload else {
            throw AppError(
                code: .realtime(.protocolMismatch),
                details: AppErrorDetails([
                    "transport_error": "invalid_command_context",
                    "expected_command_context": "realtime"
                ])
            )
        }
        eventContinuation.yield(.message(envelope))
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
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

    func shutdown() async {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}
