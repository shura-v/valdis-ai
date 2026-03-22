@testable import Valdis
import Foundation
import XCTest

final class TtsSessionTests: XCTestCase {
    func testEventsForwardedAndErrorTerminatesStream() async throws {
        let capability = TestTtsCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: ""
        )
        let session = TtsSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        capability.send(.connected)
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)

        let failure = RealtimeErrorPayload(message: "synthesis failed")
        capability.send(.error(failure))

        let second = await iterator.next()
        XCTAssertEqual(second, .error(failure))
        let third = await iterator.next()
        XCTAssertNil(third)
    }

    func testCommandsDelegateToCapability() async throws {
        let capability = TestTtsCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: ""
        )
        let session = TtsSession(
            snapshot: snapshot,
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

        let listReqs = await capability.listModelRequests
        let startReqs = await capability.startRequests
        let cancelReqs = await capability.cancellationRequests

        XCTAssertEqual(listReqs, [listRequest])
        XCTAssertEqual(startReqs, [synthesis])
        XCTAssertEqual(cancelReqs, [cancellation])
    }

    func testTeardownEmitsTypedTtsSessionUnavailableError() async throws {
        let capability = TestTtsCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: ""
        )
        let session = TtsSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        await session.teardown(reason: .networkLost)

        guard case let .error(payload)? = await iterator.next() else {
            XCTFail("Expected teardown error payload")
            return
        }
        XCTAssertEqual(
            payload.details["app_error_code"],
            AppErrorCode.session(.unavailable(.tts)).stableCode
        )
    }
}

private final class TestTtsCapability: TtsCapability {
    var modelProvisioning: (any Valdis.ModelProvisioning)? {
        get { nil }
        set { /* ignored in tests */ }
    }
    let supportsPause: Bool
    func supportedLanguages() async -> [String]? { nil }

    private let stream: AsyncStream<TtsSessionEvent>
    private let continuation: AsyncStream<TtsSessionEvent>.Continuation

    private actor State {
        var listModelRequests: [TtsModelListRequest] = []
        var startRequests: [TtsSynthesisRequest] = []
        var cancellationRequests: [TtsSynthesisCancellation] = []

        func recordList(_ r: TtsModelListRequest) { listModelRequests.append(r) }
        func recordStart(_ r: TtsSynthesisRequest) { startRequests.append(r) }
        func recordCancel(_ r: TtsSynthesisCancellation) { cancellationRequests.append(r) }

        func snapshot() -> (list: [TtsModelListRequest], start: [TtsSynthesisRequest], cancel: [TtsSynthesisCancellation]) {
            (listModelRequests, startRequests, cancellationRequests)
        }
    }

    private let state = State()

    init(supportsPause: Bool = true) {
        self.supportsPause = supportsPause
        let pair = AsyncStream<TtsSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        await state.recordList(request)
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        await state.recordStart(request)
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        await state.recordCancel(cancellation)
    }

    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        _ = paused
        _ = synthesisID
    }

    func events() -> AsyncStream<TtsSessionEvent> {
        stream
    }

    func send(_ event: TtsSessionEvent) {
        continuation.yield(event)
    }

    var listModelRequests: [TtsModelListRequest] { get async { (await state.snapshot()).list } }
    var startRequests: [TtsSynthesisRequest] { get async { (await state.snapshot()).start } }
    var cancellationRequests: [TtsSynthesisCancellation] { get async { (await state.snapshot()).cancel } }
}
