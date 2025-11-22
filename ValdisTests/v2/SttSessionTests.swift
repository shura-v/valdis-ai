@testable import Valdis
import Foundation
import XCTest

final class SttSessionTests: XCTestCase {
    func testEventsForwardedAndErrorTerminatesStream() async throws {
        let capability = TestSttCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        capability.send(.connected)
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)

        let failure = RealtimeErrorPayload(message: "microphone unavailable")
        capability.send(.error(failure))

        let second = await iterator.next()
        XCTAssertEqual(second, .error(failure))
        let end = await iterator.next()
        XCTAssertNil(end)
    }

    func testTranscriptionEventsForwarded() async throws {
        let capability = TestSttCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        let transcriptionID = UUID()
        let snapshotEvent = TranscriptionEvent.Snapshot(
            confirmedSegments: [],
            pendingSegments: [],
            languageCode: "ru"
        )
        let payload = SttTranscriptionStreamEvent(
            transcriptionID: transcriptionID,
            event: .partial(snapshotEvent)
        )
        capability.send(.transcription(payload))

        let next = await iterator.next()
        XCTAssertEqual(next, .transcription(payload))
    }

    func testCommandsDelegateToCapability() async throws {
        let capability = TestSttCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let listRequest = SttModelListRequest(requestID: UUID())
        try await session.listModels(listRequest)

        let transcription = SttTranscriptionRequest(
            transcriptionID: UUID(),
            modelID: "mock-model",
            params: STTParams(languageCode: nil)
        )
        try await session.startTranscribe(transcription)

        try await session.endTranscribe(transcriptionID: transcription.transcriptionID)

        let listReqs = await capability.listModelRequests
        XCTAssertEqual(listReqs, [listRequest])
        let startedReqs = await capability.startedRequests
        XCTAssertEqual(startedReqs, [transcription])
        let ended = await capability.endedTranscriptions
        XCTAssertEqual(ended, [transcription.transcriptionID])
    }

    func testTeardownCancelsActiveTranscriptions() async throws {
        let capability = TestSttCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let transcription = SttTranscriptionRequest(
            transcriptionID: UUID(),
            modelID: "mock-model",
            params: STTParams(languageCode: nil)
        )
        try await session.startTranscribe(transcription)
        await session.teardown()

        let ended = await capability.endedTranscriptions
        XCTAssertEqual(ended, [transcription.transcriptionID])
    }

    func testFinishedTranscriptionNotCancelledOnTeardown() async throws {
        let capability = TestSttCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: ""
        )
        let session = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let transcription = SttTranscriptionRequest(
            transcriptionID: UUID(),
            modelID: "mock-model",
            params: STTParams(languageCode: nil)
        )
        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        try await session.startTranscribe(transcription)

        capability.send(
            .transcription(
                SttTranscriptionStreamEvent(
                    transcriptionID: transcription.transcriptionID,
                    event: .finished
                )
            )
        )

        _ = await iterator.next()

        await session.teardown()

        let ended = await capability.endedTranscriptions
        XCTAssertTrue(ended.isEmpty)
    }
}

private final class TestSttCapability: SttCapability {
    var modelProvisioning: (any Valdis.ModelProvisioning)? {
        get { nil }
        set { /* ignored in tests */ }
    }

    private let stream: AsyncStream<SttSessionEvent>
    private let continuation: AsyncStream<SttSessionEvent>.Continuation

    private actor State {
        var listModelRequests: [SttModelListRequest] = []
        var startedRequests: [SttTranscriptionRequest] = []
        var endedTranscriptions: [UUID] = []

        func recordListRequest(_ r: SttModelListRequest) { listModelRequests.append(r) }
        func recordStart(_ r: SttTranscriptionRequest) { startedRequests.append(r) }
        func recordEnd(_ id: UUID) { endedTranscriptions.append(id) }

        func snapshot() -> (list: [SttModelListRequest], started: [SttTranscriptionRequest], ended: [UUID]) {
            (listModelRequests, startedRequests, endedTranscriptions)
        }
    }

    private let state = State()

    init() {
        let pair = AsyncStream<SttSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: SttModelListRequest) async throws {
        await state.recordListRequest(request)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await state.recordStart(request)
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        await state.recordEnd(transcriptionID)
    }

    func events() -> AsyncStream<SttSessionEvent> {
        stream
    }

    func send(_ event: SttSessionEvent) {
        continuation.yield(event)
    }

    var listModelRequests: [SttModelListRequest] {
        get async { (await state.snapshot()).list }
    }

    var startedRequests: [SttTranscriptionRequest] {
        get async { (await state.snapshot()).started }
    }

    var endedTranscriptions: [UUID] {
        get async { (await state.snapshot()).ended }
    }
}
