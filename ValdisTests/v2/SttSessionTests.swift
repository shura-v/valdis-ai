@testable import Valdis
import Foundation
import XCTest

final class SttSessionTests: XCTestCase {
    func testEventsForwardedAndErrorTerminatesStream() async throws {
        let capability = TestSttCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .whisper, connectionType: .onDevice)
        let session = SttSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        await capability.send(.connected)
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)

        let failure = ServerBackedErrorEvent(message: "microphone unavailable")
        await capability.send(.error(failure))

        let second = await iterator.next()
        XCTAssertEqual(second, .error(failure))
        let end = await iterator.next()
        XCTAssertNil(end)
    }

    func testCommandsDelegateToCapability() async throws {
        let capability = TestSttCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .whisper, connectionType: .onDevice)
        let session = SttSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let listRequest = SttModelListRequest(requestID: UUID())
        try await session.listModels(listRequest)

        let transcription = SttTranscriptionRequest(transcriptionID: UUID())
        try await session.startTranscribe(transcription)

        try await session.endTranscribe(transcriptionID: transcription.transcriptionID)

        let listReqs = capability.listModelRequests
        XCTAssertEqual(listReqs, [listRequest])
        let startedReqs = capability.startedRequests
        XCTAssertEqual(startedReqs, [transcription])
        let ended = capability.endedTranscriptions
        XCTAssertEqual(ended, [transcription.transcriptionID])
    }
}

private final class TestSttCapability: SttCapability {
    var modelProvisioning: (any Valdis.ModelProvisioning)?

    private let stream: AsyncStream<SttSessionEvent>
    private let continuation: AsyncStream<SttSessionEvent>.Continuation

    private var storedListModelRequests: [SttModelListRequest] = []
    private var storedStartRequests: [SttTranscriptionRequest] = []
    private var storedEndRequests: [UUID] = []

    init() {
        let pair = AsyncStream<SttSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: SttModelListRequest) async throws {
        storedListModelRequests.append(request)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        storedStartRequests.append(request)
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        storedEndRequests.append(transcriptionID)
    }

    func events() -> AsyncStream<SttSessionEvent> {
        stream
    }

    func send(_ event: SttSessionEvent) {
        continuation.yield(event)
    }

    var listModelRequests: [SttModelListRequest] {
        storedListModelRequests
    }

    var startedRequests: [SttTranscriptionRequest] {
        storedStartRequests
    }

    var endedTranscriptions: [UUID] {
        storedEndRequests
    }
}
