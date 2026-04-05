import WhisperKit
import XCTest
@testable import Valdis

final class WhisperSttCapabilityTests: XCTestCase {
    func testListModelsEmitsModelSupportEvent() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "small"])
        let service = WhisperSttCapability.ModelService(
            loadSupport: {
                support
            },
            download: { _, _, _ in
                XCTFail("Download should not be invoked")
                return URL(fileURLWithPath: "/tmp/model")
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service,
            installables: WhisperInstallablesStub.stub()
        )

        let expectation = XCTestExpectation(description: "Received model support response")
        expectation.assertForOverFulfill = true

        let stream = capability.events()
        let collector = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            for await event in stream {
                collected.append(event)
                if case .modelSupportResponse = event {
                    expectation.fulfill()
                    break
                }
            }
            return collected
        }

        try await capability.listModels(SttModelListRequest(requestID: UUID()))
        await fulfillment(of: [expectation], timeout: 1.0)
        collector.cancel()
        let events = await collector.value

        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(events.first, .connected)
        guard events.count >= 2 else {
            XCTFail("Expected model support event")
            return
        }

        if case let .modelSupportResponse(response) = events[1] {
            XCTAssertEqual(response.support, support)
        } else {
            XCTFail("Expected model support response event")
        }
    }

    func testProvisioningDownloadEmitsProgressAndCompletion() async throws {
        let progressValues: [Double] = [0.1, 0.5, 1.0]
        var receivedProgress: [Double] = []

        let service = WhisperSttCapability.ModelService(
            loadSupport: {
                STTModelSupport(defaultModel: "base", supportedModels: ["base"])
            },
            download: { variant, useBackgroundSession, progress in
                XCTAssertEqual(variant, "model")
                XCTAssertTrue(useBackgroundSession)
                for value in progressValues {
                    progress(value)
                }
                return URL(fileURLWithPath: "/tmp/model")
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service,
            installables: WhisperInstallablesStub.stub()
        )

        guard let provisioning = capability.modelProvisioning else {
            XCTFail("Expected provisioning capability")
            return
        }

        let request = ModelProvisioningRequest(
            modelID: "model",
            variant: nil,
            metadata: ["useBackgroundSession": .bool(true)]
        )
        let handle = provisioning.downloadModel(request)
        var iterator = handle.stream.makeAsyncIterator()

        let started: ProvisionEvent? = await iterator.next()
        XCTAssertEqual(started, .started)

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        } else {
            XCTFail("Expected first progress event")
        }

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        }

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        }

        if case let .completed(completed)? = await iterator.next() {
            XCTAssertEqual(completed.location, URL(fileURLWithPath: "/tmp/model"))
        } else {
            XCTFail("Expected completion event")
        }

        XCTAssertEqual(receivedProgress, progressValues)
        let terminal = await iterator.next()
        XCTAssertNil(terminal)
    }

    func testStartTranscribeEmitsTranscriptionEvents() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let expectation = XCTestExpectation(description: "Transcription events delivered")
        expectation.expectedFulfillmentCount = 2

        let collector = Task<[SttSessionEvent], Never> {
            var events: [SttSessionEvent] = []
            for await event in capability.events() {
                events.append(event)
                if case let .transcription(streamEvent) = event {
                    expectation.fulfill()
                    if case .finished = streamEvent.payload {
                        break
                    }
                }
            }
            return events
        }

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [],
            languageCode: "ru"
        )
        stream.continuation.yield(.transcriptedSegments(snapshot))
        stream.continuation.yield(.finished)
        stream.continuation.finish()

        await fulfillment(of: [expectation], timeout: 1.0)
        collector.cancel()
        let events = await collector.value
        XCTAssertTrue(events.contains { event in
            if case let .transcription(streamEvent) = event,
               case .transcriptedSegments = streamEvent.payload {
                return true
            }
            return false
        })
    }

    func testServiceTranscriptionsAreEmitted() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let collector = Task<[SttSessionEvent], Never> {
            var events: [SttSessionEvent] = []
            for await event in capability.events() {
                events.append(event)
                if case let .transcription(streamEvent) = event,
                   case .finished = streamEvent.payload {
                    break
                }
            }
            return events
        }

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        stream.continuation.yield(.transcriptedSegments(makeSnapshot("[music]")))
        stream.continuation.yield(.transcriptedSegments(makeSnapshot("Continuation...")))
        stream.continuation.yield(.transcriptedSegments(makeSnapshot("Continuation\u{2026}")))
        stream.continuation.yield(.finished)
        stream.continuation.finish()

        let events = await collector.value
        XCTAssertTrue(events.contains { event in
            if case let .transcription(streamEvent) = event,
               case .transcriptedSegments = streamEvent.payload {
                return true
            }
            return false
        })
    }

    func testTranscriptionErrorSurfacesAsTranscriptionEvent() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let collector = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            for await event in capability.events() {
                collected.append(event)
                if case let .transcription(streamEvent) = event,
                   case .error = streamEvent.payload {
                    break
                }
            }
            return collected
        }

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        stream.continuation.yield(
            .error(AppError(code: .stt(.transcriptionFailed)))
        )
        stream.continuation.finish()
        let events = await collector.value

        XCTAssertFalse(events.contains { event in
            if case .error = event { return true }
            return false
        })
        XCTAssertTrue(events.contains { event in
            if case let .transcription(streamEvent) = event,
               case let .error(error) = streamEvent.payload {
                return error.code == .stt(.transcriptionFailed)
            }
            return false
        })
    }

    func testStartTranscribeEmitsErrorOnFailure() async throws {
        enum TestError: Error { case failure }
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                throw AppError(code: .stt(.microphonePermissionDenied))
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let stream = capability.events()
        let iteratorTask = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            var iterator = stream.makeAsyncIterator()
            while let event = await iterator.next() {
                collected.append(event)
                if case .error = event {
                    break
                }
            }
            return collected
        }

        await XCTAssertThrowsErrorAsync(
            try await capability.startTranscribe(
                SttTranscriptionRequest(
                    modelID: "preferred",
                    params: STTParams()
                )
            )
        )

        let events = await iteratorTask.value
        XCTAssertTrue(events.contains { if case .error = $0 { return true } else { return false } })
    }

    func testStartTranscribeMapsInitializationErrorToModelNotInstalled() async throws {
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                throw WhisperError.initializationError("Error in reading the MIL network.")
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let stream = capability.events()
        let iteratorTask = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            var iterator = stream.makeAsyncIterator()
            while let event = await iterator.next() {
                collected.append(event)
                if case .error = event {
                    break
                }
            }
            return collected
        }

        await XCTAssertThrowsErrorAsync(
            try await capability.startTranscribe(
                SttTranscriptionRequest(
                    modelID: "preferred",
                    params: STTParams()
                )
            )
        ) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .stt(.modelNotInstalled))
        }

        let events = await iteratorTask.value
        XCTAssertTrue(events.contains { event in
            if case let .error(payload) = event {
                return payload.details["app_error_code"] == AppErrorCode.stt(.modelNotInstalled).stableCode
            }
            return false
        })
    }

    func testEndTranscribeStopsRecording() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let stopFlag = Flag()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                await stopFlag.mark()
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.endTranscribe()
        let stopDidRun = await stopFlag.isSet()
        XCTAssertTrue(stopDidRun)
    }

    func testPauseAndResumeForwardedToTranscriberAndEventsContinue() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let recorder = TranscriberRecorder()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            },
            pauseRecording: {
                await recorder.recordPause()
            },
            resumeRecording: {
                await recorder.recordResume()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let collector = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            for await event in capability.events() {
                collected.append(event)
                if case let .transcription(streamEvent) = event,
                   case .finished = streamEvent.payload {
                    break
                }
            }
            return collected
        }

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        try await capability.pauseTranscribe()
        try await capability.resumeTranscribe()

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [],
            languageCode: "en"
        )
        stream.continuation.yield(.transcriptedSegments(snapshot))
        stream.continuation.yield(.finished)
        stream.continuation.finish()

        let events = await collector.value
        let counts = await recorder.counts()
        XCTAssertEqual(counts.pause, 1)
        XCTAssertEqual(counts.resume, 1)
        XCTAssertTrue(events.contains { event in
            if case let .transcription(streamEvent) = event,
               case .transcriptedSegments = streamEvent.payload {
                return true
            }
            return false
        })
    }

    func testPauseAndResumeUseActiveTranscription() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let recorder = TranscriberRecorder()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            },
            pauseRecording: {
                await recorder.recordPause()
            },
            resumeRecording: {
                await recorder.recordResume()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        try await capability.pauseTranscribe()
        try await capability.resumeTranscribe()

        let counts = await recorder.counts()
        XCTAssertEqual(counts.pause, 1)
        XCTAssertEqual(counts.resume, 1)

        await capability.endTranscribe()
    }

    func testEndStopsActiveTranscription() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let recorder = TranscriberRecorder()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
                await recorder.recordStop()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        try await capability.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        await capability.endTranscribe()

        let counts = await recorder.counts()
        XCTAssertEqual(counts.stop, 1)
    }

    func testConcurrentStartRejectedWhilePreparing() async throws {
        let startFlag = Flag()
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                await startFlag.mark()
                try? await Task.sleep(nanoseconds: 50_000_000)
                return WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let firstRequest = SttTranscriptionRequest(
            modelID: "preferred",
            params: STTParams()
        )
        let secondRequest = SttTranscriptionRequest(
            modelID: "preferred",
            params: STTParams()
        )

        let firstStart = Task<Void, Error> {
            try await capability.startTranscribe(firstRequest, generation: 1)
        }
        await startFlag.waitUntilSet()
        await XCTAssertThrowsErrorAsync(
            try await capability.startTranscribe(secondRequest, generation: 2)
        )
        await capability.endTranscribe()
        stream.continuation.finish()
        await XCTAssertThrowsErrorAsync(
            try await firstStart.value
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testEndDuringSlowStartInvalidatesPendingGeneration() async throws {
        let startEntered = Flag()
        let allowStartToReturn = Flag()
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                await startEntered.mark()
                await allowStartToReturn.waitUntilSet()
                return WhisperTranscriberClient.RecordingSession(
                    token: UUID(),
                    events: stream.stream
                )
            },
            stopRecording: { _ in
                await allowStartToReturn.mark()
                stream.continuation.finish()
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let noTranscriptionEvents = expectation(description: "No stale transcription events")
        noTranscriptionEvents.isInverted = true

        let collector = Task<Void, Never> {
            for await event in capability.events() {
                if case .transcription = event {
                    noTranscriptionEvents.fulfill()
                    break
                }
            }
        }

        let startTask = Task<Void, Error> {
            try await capability.startTranscribe(
                SttTranscriptionRequest(
                    modelID: "preferred",
                    params: STTParams()
                ),
                generation: 1
            )
        }

        await startEntered.waitUntilSet()
        await capability.endTranscribe()
        stream.continuation.yield(.started)
        stream.continuation.yield(.transcriptedSegments(makeSnapshot("stale")))
        stream.continuation.yield(.finished)
        stream.continuation.finish()

        do {
            try await startTask.value
            XCTFail("Expected start to be cancelled after stop invalidated the pending generation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await fulfillment(of: [noTranscriptionEvents], timeout: 0.1)
        collector.cancel()
        _ = await collector.result
    }

    func testStaleSlowStartDoesNotStopNewActiveGeneration() async throws {
        let firstStartEntered = Flag()
        let allowFirstStartToReturn = Flag()
        let secondStartEntered = Flag()
        let stopRecorder = StopTokenRecorder()
        let secondStream = AsyncStream<TranscriptionEvent>.makeStream()
        let startCounter = Counter()
        let firstToken = UUID()
        let secondToken = UUID()

        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                let callIndex = await startCounter.increment()
                if callIndex == 1 {
                    await firstStartEntered.mark()
                    await allowFirstStartToReturn.waitUntilSet()
                    return WhisperTranscriberClient.RecordingSession(
                        token: firstToken,
                        events: AsyncStream { _ in }
                    )
                }
                await secondStartEntered.mark()
                return WhisperTranscriberClient.RecordingSession(
                    token: secondToken,
                    events: secondStream.stream
                )
            },
            stopRecording: { token in
                await stopRecorder.recordStop(token)
                if token == nil || token == secondToken {
                    secondStream.continuation.finish()
                }
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: .live,
            transcriber: transcriber,
            installables: WhisperInstallablesStub.stub()
        )

        let request = SttTranscriptionRequest(
            modelID: "preferred",
            params: STTParams()
        )

        let firstStart = Task<Void, Error> {
            try await capability.startTranscribe(request, generation: 1)
        }

        await firstStartEntered.waitUntilSet()
        await capability.endTranscribe()
        let secondStart = Task<Void, Error> {
            try await capability.startTranscribe(request, generation: 3)
        }
        await secondStartEntered.waitUntilSet()

        await allowFirstStartToReturn.mark()

        do {
            try await firstStart.value
            XCTFail("Expected stale first start to be cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try await secondStart.value

        let recordedTokens = await stopRecorder.tokens()
        XCTAssertTrue(recordedTokens.contains(firstToken))
        XCTAssertFalse(recordedTokens.contains(secondToken))
        XCTAssertTrue(recordedTokens.contains(nil))
    }
}

private extension WhisperSttCapabilityTests {
    func startCommand(
        _ request: SttTranscriptionRequest,
        generation: UInt64 = 1
    ) -> SttStartCommand {
        SttStartCommand(
            request: request,
            generation: generation
        )
    }

    func makeSnapshot(_ text: String) -> TranscriptionEvent.Snapshot {
        TranscriptionEvent.Snapshot(
            transcripts: [TranscriptionEvent.Segment(text: text)],
            languageCode: nil
        )
    }
}

private extension WhisperSttCapability {
    func startTranscribe(
        _ request: SttTranscriptionRequest,
        generation: UInt64 = 1
    ) async throws {
        try await startTranscribe(
            SttStartCommand(
                request: request,
                generation: generation
            )
        )
    }
}

private final actor TranscriberRecorder {
    private(set) var pauseCount: Int = 0
    private(set) var resumeCount: Int = 0
    private(set) var stopCount: Int = 0

    func recordPause() {
        pauseCount += 1
    }

    func recordResume() {
        resumeCount += 1
    }

    func recordStop() {
        stopCount += 1
    }

    func counts() -> (pause: Int, resume: Int, stop: Int) {
        (pauseCount, resumeCount, stopCount)
    }
}

private final actor StopTokenRecorder {
    private var recordedTokens: [UUID?] = []

    func recordStop(_ token: UUID?) {
        recordedTokens.append(token)
    }

    func tokens() -> [UUID?] {
        recordedTokens
    }
}

private actor Flag {
    private var value = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func mark() {
        guard value == false else { return }
        value = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func isSet() -> Bool {
        value
    }

    func waitUntilSet() async {
        if value {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private actor Counter {
    private var value = 0

    func increment() -> Int {
        value += 1
        return value
    }
}
