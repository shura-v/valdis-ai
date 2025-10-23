@testable import Valdis
import Foundation
import XCTest

final class TtsSessionTests: XCTestCase {
    func testEventsForwardedAndErrorTerminatesStream() async throws {
        let capability = TestTtsCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .apple, connectionType: .onDevice)
        let session = TtsSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        await capability.send(.connected)
        XCTAssertEqual(await iterator.next(), .connected)

        let failure = ServerBackedErrorEvent(message: "synthesis failed")
        await capability.send(.error(failure))

        XCTAssertEqual(await iterator.next(), .error(failure))
        XCTAssertNil(await iterator.next())
    }

    func testCommandsDelegateToCapability() async throws {
        let capability = TestTtsCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .apple, connectionType: .onDevice)
        let session = TtsSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let listRequest = TtsModelListRequest(requestID: UUID())
        try await session.listModels(listRequest)

        let synthesis = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: "voice"
        )
        try await session.startSynthesis(synthesis)

        let cancellation = TtsSynthesisCancellation(synthesisID: synthesis.synthesisID)
        try await session.cancelSynthesis(cancellation)

        XCTAssertEqual(await capability.listModelRequests, [listRequest])
        XCTAssertEqual(await capability.startRequests, [synthesis])
        XCTAssertEqual(await capability.cancellationRequests, [cancellation])
    }
}

private actor TestTtsCapability: TtsCapability {
    private let stream: AsyncStream<TtsSessionEvent>
    private let continuation: AsyncStream<TtsSessionEvent>.Continuation

    private var storedListModelRequests: [TtsModelListRequest] = []
    private var storedStartRequests: [TtsSynthesisRequest] = []
    private var storedCancellationRequests: [TtsSynthesisCancellation] = []

    init() {
        let pair = AsyncStream<TtsSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        storedListModelRequests.append(request)
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        storedStartRequests.append(request)
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        storedCancellationRequests.append(cancellation)
    }

    func events() -> AsyncStream<TtsSessionEvent> {
        stream
    }

    func send(_ event: TtsSessionEvent) {
        continuation.yield(event)
    }

    var listModelRequests: [TtsModelListRequest] {
        get async { storedListModelRequests }
    }

    var startRequests: [TtsSynthesisRequest] {
        get async { storedStartRequests }
    }

    var cancellationRequests: [TtsSynthesisCancellation] {
        get async { storedCancellationRequests }
    }
}
