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
        XCTAssertEqual(await iterator.next(), .connected)

        let failure = ServerBackedErrorEvent(message: "microphone unavailable")
        await capability.send(.error(failure))

        XCTAssertEqual(await iterator.next(), .error(failure))
        XCTAssertNil(await iterator.next())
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

        XCTAssertEqual(await capability.listModelRequests, [listRequest])
        XCTAssertEqual(await capability.startedRequests, [transcription])
        XCTAssertEqual(await capability.endedTranscriptions, [transcription.transcriptionID])
    }
}

private actor TestSttCapability: SttCapability {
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
        get async { storedListModelRequests }
    }

    var startedRequests: [SttTranscriptionRequest] {
        get async { storedStartRequests }
    }

    var endedTranscriptions: [UUID] {
        get async { storedEndRequests }
    }
}
