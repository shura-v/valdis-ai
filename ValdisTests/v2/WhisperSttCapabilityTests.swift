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
                stream.stream
            },
            stopRecording: {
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
                    if case .finished = streamEvent.event {
                        break
                    }
                }
            }
            return events
        }

        let transcriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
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
               case .transcriptedSegments = streamEvent.event {
                return true
            }
            return false
        })
    }

    func testServiceTranscriptionsAreEmitted() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                stream.stream
            },
            stopRecording: {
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
                   case .finished = streamEvent.event {
                    break
                }
            }
            return events
        }

        let transcriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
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
               case .transcriptedSegments = streamEvent.event {
                return true
            }
            return false
        })
    }

    func testTranscriptionErrorSurfacesAsTranscriptionEvent() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                stream.stream
            },
            stopRecording: {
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
                   case .error = streamEvent.event {
                    break
                }
            }
            return collected
        }

        let transcriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
                modelID: "preferred",
                params: STTParams()
            )
        )

        stream.continuation.yield(
            .error(CapabilityError(code: .unknown, message: "mic issue"))
        )
        stream.continuation.finish()
        let events = await collector.value

        XCTAssertFalse(events.contains { event in
            if case .error = event { return true }
            return false
        })
        XCTAssertTrue(events.contains { event in
            if case let .transcription(streamEvent) = event,
               case let .error(error) = streamEvent.event {
                return error.message == "mic issue"
            }
            return false
        })
    }

    func testStartTranscribeEmitsErrorOnFailure() async throws {
        enum TestError: Error { case failure }
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                throw CapabilityError(code: .microphonePermissionDenied)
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
                    transcriptionID: UUID(),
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
                    transcriptionID: UUID(),
                    modelID: "preferred",
                    params: STTParams()
                )
            )
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .modelNotInstalled)
        }

        let events = await iteratorTask.value
        XCTAssertTrue(events.contains { event in
            if case let .error(payload) = event {
                return payload.details["code"] == CapabilityError.Code.modelNotInstalled.rawValue
            }
            return false
        })
    }

    func testEndTranscribeStopsRecording() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let stopFlag = Flag()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                stream.stream
            },
            stopRecording: {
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

        let transcriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
                modelID: "preferred",
                params: STTParams()
            )
        )
        try await capability.endTranscribe(transcriptionID: transcriptionID)
        let stopDidRun = await stopFlag.isSet()
        XCTAssertTrue(stopDidRun)
    }

    func testPauseAndResumeForwardedToTranscriberAndEventsContinue() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let recorder = TranscriberRecorder()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                stream.stream
            },
            stopRecording: {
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
                   case .finished = streamEvent.event {
                    break
                }
            }
            return collected
        }

        let transcriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
                modelID: "preferred",
                params: STTParams()
            )
        )
        try await capability.pauseTranscribe(transcriptionID: transcriptionID)
        try await capability.resumeTranscribe(transcriptionID: transcriptionID)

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
               case .transcriptedSegments = streamEvent.event {
                return true
            }
            return false
        })
    }

    func testPauseOrResumeWithUnknownTranscriptionIDThrows() async throws {
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let recorder = TranscriberRecorder()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                stream.stream
            },
            stopRecording: {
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

        let activeTranscriptionID = UUID()
        try await capability.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: activeTranscriptionID,
                modelID: "preferred",
                params: STTParams()
            )
        )

        let unknownID = UUID()
        await XCTAssertThrowsErrorAsync(
            try await capability.pauseTranscribe(transcriptionID: unknownID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        await XCTAssertThrowsErrorAsync(
            try await capability.resumeTranscribe(transcriptionID: unknownID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        let counts = await recorder.counts()
        XCTAssertEqual(counts.pause, 0)
        XCTAssertEqual(counts.resume, 0)

        try await capability.endTranscribe(transcriptionID: activeTranscriptionID)
    }

    func testConcurrentStartRejectedWhilePreparing() async throws {
        let startFlag = Flag()
        let stream = AsyncStream<TranscriptionEvent>.makeStream()
        let transcriber = WhisperTranscriberClient.test(
            startRecording: { _ in
                await startFlag.mark()
                try? await Task.sleep(nanoseconds: 50_000_000)
                return stream.stream
            },
            stopRecording: {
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
            transcriptionID: UUID(),
            modelID: "preferred",
            params: STTParams()
        )
        let secondRequest = SttTranscriptionRequest(
            transcriptionID: UUID(),
            modelID: "preferred",
            params: STTParams()
        )

        async let firstStart: Void = capability.startTranscribe(firstRequest)
        await startFlag.waitUntilSet()
        await XCTAssertThrowsErrorAsync(
            try await capability.startTranscribe(secondRequest)
        )
        try await capability.endTranscribe(transcriptionID: firstRequest.transcriptionID)
        stream.continuation.finish()
        try await firstStart
    }
}

private extension WhisperSttCapabilityTests {
    func makeSnapshot(_ text: String) -> TranscriptionEvent.Snapshot {
        TranscriptionEvent.Snapshot(
            transcripts: [TranscriptionEvent.Segment(text: text)],
            languageCode: nil
        )
    }
}

private final actor TranscriberRecorder {
    private(set) var pauseCount: Int = 0
    private(set) var resumeCount: Int = 0

    func recordPause() {
        pauseCount += 1
    }

    func recordResume() {
        resumeCount += 1
    }

    func counts() -> (pause: Int, resume: Int) {
        (pauseCount, resumeCount)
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
