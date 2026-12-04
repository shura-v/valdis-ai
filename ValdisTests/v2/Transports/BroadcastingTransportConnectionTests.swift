import XCTest
@testable import Valdis

final class BroadcastingTransportConnectionTests: XCTestCase {
    func testEventsAreBroadcastToAllSubscribers() async {
        let base = PassthroughTransportConnection()
        let transport = BroadcastingTransportConnection(base: base)

        let firstStream = transport.events()
        let secondStream = transport.events()

        let firstTask = Task { await collectEvents(stream: firstStream, count: 2) }
        let secondTask = Task { await collectEvents(stream: secondStream, count: 2) }

        base.emit(.connected)
        base.emit(.disconnected(RealtimeSessionDisconnection(reason: "drop", willRetry: true)))
        base.finish()

        let first = await firstTask.value
        let second = await secondTask.value

        XCTAssertEqual(first, [
            .connected,
            .disconnected(RealtimeSessionDisconnection(reason: "drop", willRetry: true))
        ])
        XCTAssertEqual(first, second)
    }

    func testProvisioningEventsAreBroadcast() async {
        let base = PassthroughTransportConnection()
        let transport = BroadcastingTransportConnection(base: base)

        let firstStream = transport.provisioningEvents()
        let secondStream = transport.provisioningEvents()

        let firstTask = Task { await collectProvisionEvents(stream: firstStream, count: 1) }
        let secondTask = Task { await collectProvisionEvents(stream: secondStream, count: 1) }

        base.emitProvision(.progress(.init(completedUnitCount: 0, totalUnitCount: 1, fractionCompleted: nil)))
        base.finish()

        let first = await firstTask.value
        let second = await secondTask.value

        XCTAssertEqual(first, [.progress(.init(completedUnitCount: 0, totalUnitCount: 1, fractionCompleted: nil))])
        XCTAssertEqual(first, second)
    }

    func testProvisioningEventsReplayLastValueForNewSubscribers() async {
        let base = PassthroughTransportConnection()
        let transport = BroadcastingTransportConnection(base: base)

        base.emitProvision(.progress(.init(completedUnitCount: 42, totalUnitCount: 100, fractionCompleted: 0.42)))

        let replayed = await collectProvisionEvents(stream: transport.provisioningEvents(), count: 1)
        XCTAssertEqual(replayed, [
            .progress(.init(completedUnitCount: 42, totalUnitCount: 100, fractionCompleted: 0.42))
        ])
    }

    func testEventsReplayLastValueForNewSubscribers() async {
        let base = PassthroughTransportConnection()
        let transport = BroadcastingTransportConnection(base: base)

        base.emit(.connected)

        let replayed = await collectEvents(stream: transport.events(), count: 1)
        XCTAssertEqual(replayed, [.connected])
    }

    func testImmediateEventAfterSubscribeIsNotMissedWhenFollowedByAnotherEvent() async {
        let base = PassthroughTransportConnection()
        let transport = BroadcastingTransportConnection(base: base)

        let stream = transport.events()
        let first = RealtimeSessionEvent.connected
        let second = RealtimeSessionEvent.disconnected(
            RealtimeSessionDisconnection(reason: "drop", willRetry: true)
        )

        base.emit(first)
        base.emit(second)
        base.finish()

        let received = await collectEvents(stream: stream, count: 2)
        XCTAssertEqual(received, [first, second])
    }
}

private func collectEvents(
    stream: AsyncStream<RealtimeSessionEvent>,
    count: Int
) async -> [RealtimeSessionEvent] {
    var iterator = stream.makeAsyncIterator()
    var values: [RealtimeSessionEvent] = []
    while values.count < count, let next = await iterator.next() {
        values.append(next)
    }
    return values
}

private func collectProvisionEvents(
    stream: AsyncStream<ProvisionEvent>,
    count: Int
) async -> [ProvisionEvent] {
    var iterator = stream.makeAsyncIterator()
    var values: [ProvisionEvent] = []
    while values.count < count, let next = await iterator.next() {
        values.append(next)
    }
    return values
}

private final class PassthroughTransportConnection: TransportConnection {
    let policy = SessionPolicy()

    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let provisioningStream: AsyncStream<ProvisionEvent>
    private let provisioningContinuation: AsyncStream<ProvisionEvent>.Continuation

    init() {
        let eventPair = AsyncStream.makeStream(of: RealtimeSessionEvent.self, bufferingPolicy: .unbounded)
        eventStream = eventPair.stream
        eventContinuation = eventPair.continuation

        let provisioningPair = AsyncStream.makeStream(of: ProvisionEvent.self, bufferingPolicy: .unbounded)
        provisioningStream = provisioningPair.stream
        provisioningContinuation = provisioningPair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningStream
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func shutdown() async {
        finish()
    }

    func emit(_ event: RealtimeSessionEvent) {
        eventContinuation.yield(event)
    }

    func emitProvision(_ event: ProvisionEvent) {
        provisioningContinuation.yield(event)
    }

    func finish() {
        eventContinuation.finish()
        provisioningContinuation.finish()
    }
}
