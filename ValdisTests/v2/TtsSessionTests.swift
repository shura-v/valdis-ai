@testable import Valdis
import Foundation
import XCTest

final class TtsSessionTests: XCTestCase {
    func testEventsForwardedAndErrorDoesNotTerminateStream() async throws {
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

        let initial = await iterator.next()
        XCTAssertEqual(initial, .playbackStateChanged(.idle))

        capability.send(.connected)
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)

        let failure = RealtimeErrorPayload(message: "synthesis failed")
        capability.send(.error(failure))

        let second = await iterator.next()
        XCTAssertEqual(second, .error(failure))

        capability.send(.connected)
        let third = await iterator.next()
        XCTAssertEqual(third, .connected)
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

    func testPlaybackStateTransitionsFollowSingleOwnerPhase() async throws {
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
        let iterator = AsyncStreamIteratorBox(events)

        let initialEvent = await nextValue(from: iterator)
        XCTAssertEqual(initialEvent, .playbackStateChanged(.idle))

        let initialState = await session.playbackState()
        XCTAssertEqual(initialState, .idle)

        let synthesisID = UUID()
        try await session.startSynthesis(
            TtsSynthesisRequest(
                synthesisID: synthesisID,
                text: "Hello",
                modelID: "voice"
            )
        )
        let preparingEvent = await nextValue(from: iterator)
        XCTAssertEqual(preparingEvent, .playbackStateChanged(.preparing))
        let preparingState = await session.playbackState()
        XCTAssertEqual(preparingState, .preparing)

        let startedEvent = TtsSessionEvent.playback(
            .init(synthesisID: synthesisID, event: .started)
        )
        capability.send(startedEvent)
        let speakingEvent = await nextValue(from: iterator)
        XCTAssertEqual(speakingEvent, .playbackStateChanged(.speaking))
        let startedAcknowledgment = await nextValue(from: iterator)
        XCTAssertEqual(startedAcknowledgment, startedEvent)
        let speakingState = await session.playbackState()
        XCTAssertEqual(speakingState, .speaking)

        try await session.cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesisID))
        let stoppingEvent = await nextValue(from: iterator)
        XCTAssertEqual(stoppingEvent, .playbackStateChanged(.stopping))
        let stoppingState = await session.playbackState()
        XCTAssertEqual(stoppingState, .stopping)

        let cancelledEvent = TtsSessionEvent.playback(
            .init(synthesisID: synthesisID, event: .cancelled)
        )
        capability.send(cancelledEvent)
        let idleEvent = await nextValue(from: iterator)
        XCTAssertEqual(idleEvent, .playbackStateChanged(.idle))
        let cancelledAcknowledgment = await nextValue(from: iterator)
        XCTAssertEqual(cancelledAcknowledgment, cancelledEvent)
        let finalState = await session.playbackState()
        XCTAssertEqual(finalState, .idle)
    }

    func testLateStartedEventDoesNotReopenStoppingPlayback() async throws {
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
        let iterator = AsyncStreamIteratorBox(events)

        let initialEvent = await nextValue(from: iterator)
        XCTAssertEqual(initialEvent, .playbackStateChanged(.idle))

        let synthesisID = UUID()
        try await session.startSynthesis(
            TtsSynthesisRequest(
                synthesisID: synthesisID,
                text: "Hello",
                modelID: "voice"
            )
        )
        let preparingEvent = await nextValue(from: iterator)
        XCTAssertEqual(preparingEvent, .playbackStateChanged(.preparing))

        try await session.cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesisID))
        let stoppingEvent = await nextValue(from: iterator)
        XCTAssertEqual(stoppingEvent, .playbackStateChanged(.stopping))

        let lateStartedEvent = TtsSessionEvent.playback(
            .init(synthesisID: synthesisID, event: .started)
        )
        capability.send(lateStartedEvent)
        let lateStartedAcknowledgment = await nextValue(from: iterator)
        XCTAssertEqual(lateStartedAcknowledgment, lateStartedEvent)
        let stateAfterLateStarted = await session.playbackState()
        XCTAssertEqual(stateAfterLateStarted, .stopping)

        let cancelledEvent = TtsSessionEvent.playback(
            .init(synthesisID: synthesisID, event: .cancelled)
        )
        capability.send(cancelledEvent)
        let idleEvent = await nextValue(from: iterator)
        XCTAssertEqual(idleEvent, .playbackStateChanged(.idle))
        let cancelledAcknowledgment = await nextValue(from: iterator)
        XCTAssertEqual(cancelledAcknowledgment, cancelledEvent)
        let finalState = await session.playbackState()
        XCTAssertEqual(finalState, .idle)
    }

    func testStartSynthesisCancelsPreviousPlaybackBeforeStartingNewOne() async throws {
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
        let iterator = AsyncStreamIteratorBox(events)
        let initialEvent = await nextValue(from: iterator)
        XCTAssertEqual(initialEvent, .playbackStateChanged(.idle))

        let firstID = UUID()
        try await session.startSynthesis(
            TtsSynthesisRequest(
                synthesisID: firstID,
                text: "First",
                modelID: "voice"
            )
        )
        let preparingEvent = await nextValue(from: iterator)
        XCTAssertEqual(preparingEvent, .playbackStateChanged(.preparing))
        let startedEvent = TtsSessionEvent.playback(
            .init(synthesisID: firstID, event: .started)
        )
        capability.send(startedEvent)
        let speakingEvent = await nextValue(from: iterator)
        XCTAssertEqual(speakingEvent, .playbackStateChanged(.speaking))
        let startedAcknowledgment = await nextValue(from: iterator)
        XCTAssertEqual(startedAcknowledgment, startedEvent)
        let firstSpeakingState = await session.playbackState()
        XCTAssertEqual(firstSpeakingState, .speaking)

        let secondID = UUID()
        try await session.startSynthesis(
            TtsSynthesisRequest(
                synthesisID: secondID,
                text: "Second",
                modelID: "voice"
            )
        )

        let startReqs = await capability.startRequests
        let cancelReqs = await capability.cancellationRequests

        XCTAssertEqual(startReqs.map(\.synthesisID), [firstID, secondID])
        XCTAssertEqual(cancelReqs.map(\.synthesisID), [firstID])
        let secondPreparingState = await session.playbackState()
        XCTAssertEqual(secondPreparingState, .preparing)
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
        _ = await iterator.next()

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

    func testStartPlaybackDoesNotEmitFailedWhenStartIsCancelled() async throws {
        let capability = TestTtsCapability(startError: CancellationError())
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )
        let stream = try await session.startPlayback(text: "Hello", languageCode: nil)
        var iterator = stream.makeAsyncIterator()

        let firstEvent = await iterator.next()
        XCTAssertNil(firstEvent)
    }

    func testCancelledPlaybackCompletesWithoutFailure() async throws {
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )
        let stream = try await session.startPlayback(text: "Hello", languageCode: nil)
        var iterator = stream.makeAsyncIterator()
        let synthesisID = try await waitForSynthesisRequestCount(1, in: capability)

        capability.send(.playback(.init(synthesisID: synthesisID, event: .started)))
        guard case let .started(startedID)? = await iterator.next() else {
            XCTFail("Expected started event")
            return
        }
        XCTAssertEqual(startedID, synthesisID)

        capability.send(.playback(.init(synthesisID: synthesisID, event: .cancelled)))
        let terminalEvent = await iterator.next()
        XCTAssertNil(terminalEvent)
    }

    func testSessionRemainsUsableAfterPlaybackError() async throws {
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )

        let firstPlayback = try await session.startPlayback(text: "First", languageCode: nil)
        var firstIterator = firstPlayback.makeAsyncIterator()
        let firstSynthesisID = try await waitForSynthesisRequestCount(1, in: capability)

        let failure = RealtimeErrorPayload(message: "synthesis failed")
        capability.send(.error(failure))

        guard case let .failed(failedSynthesisID, appError)? = await firstIterator.next() else {
            XCTFail("Expected first playback failure")
            return
        }
        XCTAssertEqual(failedSynthesisID, firstSynthesisID)
        XCTAssertEqual(appError.underlying?.description, failure.message)
        let firstTerminalEvent = await firstIterator.next()
        XCTAssertNil(firstTerminalEvent)

        let secondPlayback = try await session.startPlayback(text: "Second", languageCode: nil)
        var secondIterator = secondPlayback.makeAsyncIterator()
        let secondSynthesisID = try await waitForSynthesisRequestCount(2, in: capability)

        capability.send(.playback(.init(synthesisID: secondSynthesisID, event: .started)))
        capability.send(.playback(.init(synthesisID: secondSynthesisID, event: .finished)))

        guard case let .started(startedSynthesisID)? = await secondIterator.next() else {
            XCTFail("Expected second playback start")
            return
        }
        XCTAssertEqual(startedSynthesisID, secondSynthesisID)
        let secondTerminalEvent = await secondIterator.next()
        XCTAssertNil(secondTerminalEvent)
    }

    func testStartPlaybackWhileStoppingTransitionsToNextPreparingState() async throws {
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )

        let firstPlayback = try await session.startPlayback(text: "First", languageCode: nil)
        let firstIterator = AsyncStreamIteratorBox(firstPlayback)
        let firstSynthesisID = try await waitForSynthesisRequestCount(1, in: capability)

        capability.send(.playback(.init(synthesisID: firstSynthesisID, event: .started)))
        guard case let .started(startedFirstID)? = await nextValue(from: firstIterator) else {
            XCTFail("Expected first playback start")
            return
        }
        XCTAssertEqual(startedFirstID, firstSynthesisID)

        try await session.stopPlayback()
        let stoppingState = await session.playbackState()
        XCTAssertEqual(stoppingState, .stopping)

        let secondPlayback = try await session.startPlayback(text: "Second", languageCode: nil)
        let secondIterator = AsyncStreamIteratorBox(secondPlayback)
        let secondSynthesisID = try await waitForSynthesisRequestCount(2, in: capability)

        let preparingStateAfterRestart = await session.playbackState()
        XCTAssertEqual(preparingStateAfterRestart, .preparing)

        capability.send(.playback(.init(synthesisID: firstSynthesisID, event: .cancelled)))
        let firstTerminalEvent = await nextValue(from: firstIterator)
        XCTAssertNil(firstTerminalEvent)
        let preparingStateAfterStaleCancel = await session.playbackState()
        XCTAssertEqual(preparingStateAfterStaleCancel, .preparing)

        capability.send(.playback(.init(synthesisID: secondSynthesisID, event: .started)))
        guard case let .started(startedSecondID)? = await nextValue(from: secondIterator) else {
            XCTFail("Expected second playback start")
            return
        }
        XCTAssertEqual(startedSecondID, secondSynthesisID)
    }

    func testDisconnectedWithoutAppErrorMapsToSessionUnavailableFailure() async throws {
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )
        let stream = try await session.startPlayback(text: "Hello", languageCode: nil)
        var iterator = stream.makeAsyncIterator()
        let synthesisID = try await waitForSynthesisRequestCount(1, in: capability)

        capability.send(
            .disconnected(
                RealtimeSessionDisconnection(
                    reason: "socket dropped",
                    willRetry: false
                )
            )
        )

        guard case let .failed(failedSynthesisID, appError)? = await iterator.next() else {
            XCTFail("Expected failure event")
            return
        }
        XCTAssertEqual(failedSynthesisID, synthesisID)
        XCTAssertEqual(appError.code, .session(.unavailable(.tts)))
    }

    func testPlaybackEndedEarlyMapsToScopedPlaybackError() async throws {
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

        try await session.prepareSelection(
            providerID: snapshot.id,
            resourceID: "voice",
            params: TTSParams(voiceID: "voice")
        )
        let stream = try await session.startPlayback(text: "Hello", languageCode: nil)
        var iterator = stream.makeAsyncIterator()
        let synthesisID = try await waitForSynthesisRequestCount(1, in: capability)

        capability.send(.playback(.init(synthesisID: synthesisID, event: .started)))
        guard case let .started(startedID)? = await iterator.next() else {
            XCTFail("Expected started event")
            return
        }
        XCTAssertEqual(startedID, synthesisID)

        capability.finishEvents()

        guard case let .failed(failedSynthesisID, appError)? = await iterator.next() else {
            XCTFail("Expected failure event")
            return
        }
        XCTAssertEqual(failedSynthesisID, synthesisID)
        XCTAssertEqual(appError.code, .tts(.playbackEndedEarly))
        let terminalEvent = await iterator.next()
        XCTAssertNil(terminalEvent)
    }
}

private actor AsyncStreamIteratorBox<Element: Sendable> {
    private var iterator: AsyncStream<Element>.Iterator

    init(_ stream: AsyncStream<Element>) {
        iterator = stream.makeAsyncIterator()
    }

    func next() async -> Element? {
        var currentIterator = iterator
        let value = await currentIterator.next(isolation: self)
        iterator = currentIterator
        return value
    }
}

private enum AsyncStreamWaitResult<Element: Sendable>: Sendable {
    case value(Element?)
    case timedOut
}

private func nextValue<Element: Sendable>(
    from iterator: AsyncStreamIteratorBox<Element>,
    timeout: Duration = .seconds(1),
    file: StaticString = #filePath,
    line: UInt = #line
) async -> Element? {
    let result = await withTaskGroup(of: AsyncStreamWaitResult<Element>.self) { group in
        group.addTask {
            .value(await iterator.next())
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return .timedOut
        }

        let result = await group.next() ?? .timedOut
        group.cancelAll()
        return result
    }

    switch result {
    case let .value(value):
        return value
    case .timedOut:
        XCTFail("Timed out waiting for the next stream value", file: file, line: line)
        return nil
    }
}

private func waitForSynthesisRequestCount(
    _ expectedCount: Int,
    in capability: TestTtsCapability,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> UUID {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        let startRequests = await capability.startRequests
        if startRequests.count >= expectedCount,
           let synthesisID = startRequests.last?.synthesisID {
            return synthesisID
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected synthesis request count \(expectedCount)", file: file, line: line)
    throw XCTSkip("Missing synthesis request")
}

final class TestTtsCapability: TtsCapability {
    var modelProvisioning: (any Valdis.ModelProvisioning)? {
        get { nil }
        set { /* ignored in tests */ }
    }
    let supportsPause: Bool
    func supportedLanguages() async -> [String]? { nil }

    private let stream: AsyncStream<TtsSessionEvent>
    private let continuation: AsyncStream<TtsSessionEvent>.Continuation
    private let startError: Error?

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

    init(supportsPause: Bool = true, startError: Error? = nil) {
        self.supportsPause = supportsPause
        self.startError = startError
        let pair = AsyncStream<TtsSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        await state.recordList(request)
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        await state.recordStart(request)
        if let startError {
            throw startError
        }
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

    func finishEvents() {
        continuation.finish()
    }

    var listModelRequests: [TtsModelListRequest] { get async { (await state.snapshot()).list } }
    var startRequests: [TtsSynthesisRequest] { get async { (await state.snapshot()).start } }
    var cancellationRequests: [TtsSynthesisCancellation] { get async { (await state.snapshot()).cancel } }
}
