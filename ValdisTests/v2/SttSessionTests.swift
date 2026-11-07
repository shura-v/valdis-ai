import XCTest

@testable import Valdis

final class SttSessionTests: XCTestCase {
    func testPauseResumeAndEndForwardToActiveTranscription() async throws {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        let started = Task<Void, Never> {
            let events = await session.transcriptionEvents()
            for await event in events where event == .started {
                break
            }
        }

        try await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await started.value
        try await session.pauseTranscribe()
        try await session.resumeTranscribe()
        await session.endTranscribe()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
        XCTAssertEqual(calls.pauseCount, 1)
        XCTAssertEqual(calls.resumeCount, 1)
        XCTAssertEqual(calls.endCount, 1)
    }

    func testPauseAndResumeFailWithoutActiveTranscription() async {
        let capability = RecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        await XCTAssertThrowsErrorAsync(try await session.pauseTranscribe()) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .stt(.transcriptionNotFound))
        }

        await XCTAssertThrowsErrorAsync(try await session.resumeTranscribe()) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .stt(.transcriptionNotFound))
        }
    }

    func testTranscriptionEventsIgnoreLateTerminalEventsFromPreviousRun() async {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let collector = Task<[TranscriptionEvent], Never> {
            var collected: [TranscriptionEvent] = []
            let events = await session.transcriptionEvents()
            for await event in events {
                collected.append(event)
                if event == .finished {
                    break
                }
            }
            return collected
        }

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .finished)))
        await capability.emit(.transcription(.init(generation: 2, payload: .started)))
        await capability.emit(.transcription(.init(generation: 2, payload: .finished)))

        let events = await collector.value
        XCTAssertEqual(
            events.filter { event in
                if case .finished = event {
                    return true
                }
                return false
            }.count,
            1
        )
        XCTAssertEqual(events.last, .finished)
    }

    func testTranscriptionEventsIgnoreLateStartedEventsFromPreviousRun() async {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let collector = Task<[TranscriptionEvent], Never> {
            var collected: [TranscriptionEvent] = []
            let events = await session.transcriptionEvents()
            for await event in events {
                collected.append(event)
                if event == .finished {
                    break
                }
            }
            return collected
        }

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await capability.emit(.transcription(.init(generation: 2, payload: .started)))
        await capability.emit(.transcription(.init(generation: 2, payload: .finished)))

        let events = await collector.value
        XCTAssertEqual(events, [.started, .finished])
    }

    func testTranscriptionEventsIgnoreLateErrorEventsFromPreviousRun() async {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let collector = Task<[TranscriptionEvent], Never> {
            var collected: [TranscriptionEvent] = []
            let events = await session.transcriptionEvents()
            for await event in events {
                collected.append(event)
                if event == .finished {
                    break
                }
            }
            return collected
        }

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        let staleError = AppError(code: .stt(.transcriptionFailed))
        await capability.emit(.transcription(.init(generation: 1, payload: .error(staleError))))
        await capability.emit(.transcription(.init(generation: 2, payload: .started)))
        await capability.emit(.transcription(.init(generation: 2, payload: .finished)))

        let events = await collector.value
        XCTAssertEqual(events, [.started, .finished])
    }

    func testTranscriptionEventsForwardTerminalEventWithoutPriorStarted() async {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let collector = Task<[TranscriptionEvent], Never> {
            var collected: [TranscriptionEvent] = []
            let events = await session.transcriptionEvents()
            for await event in events {
                collected.append(event)
                if case .error = event {
                    break
                }
            }
            return collected
        }

        try? await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        let error = AppError(code: .stt(.transcriptionFailed))
        await capability.emit(.transcription(.init(generation: 1, payload: .error(error))))

        let events = await collector.value
        XCTAssertEqual(events, [.error(error)])
    }

    func testTerminalTranscriptionEventsClearActiveSessionState() async throws {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let collector = Task<Void, Never> {
            let events = await session.transcriptionEvents()
            for await event in events {
                if event == .finished {
                    break
                }
            }
        }

        try await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .finished)))
        await collector.value

        await XCTAssertThrowsErrorAsync(try await session.pauseTranscribe()) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .stt(.transcriptionNotFound))
        }

        try await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 2)
        XCTAssertEqual(calls.endCount, 0)
    }

    func testLateTerminalEventDoesNotClearNewActiveRun() async throws {
        let capability = StreamingRecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        try await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))

        try await session.startTranscribe(
            SttTranscriptionRequest(
                modelID: "preferred",
                params: STTParams()
            )
        )
        actor SubscriptionReadyBox {
            private var continuation: CheckedContinuation<Void, Never>?
            private var isReady = false

            func install(_ continuation: CheckedContinuation<Void, Never>) {
                // resume() may run before install(); without the flag that wake-up is lost.
                if isReady {
                    continuation.resume()
                } else {
                    self.continuation = continuation
                }
            }

            func resume() {
                isReady = true
                continuation?.resume()
                continuation = nil
            }
        }

        let subscriptionReadyBox = SubscriptionReadyBox()
        let started = Task<Void, Never> {
            let events = await session.transcriptionEvents()
            await subscriptionReadyBox.resume()
            for await event in events where event == .started {
                break
            }
        }
        await withCheckedContinuation { continuation in
            Task<Void, Never> {
                await subscriptionReadyBox.install(continuation)
            }
        }
        await capability.emit(.transcription(.init(generation: 1, payload: .finished)))
        await capability.emit(.transcription(.init(generation: 2, payload: .started)))
        await started.value

        try await session.pauseTranscribe()
        try await session.resumeTranscribe()
        await session.endTranscribe()

        let calls = await capability.calls()
        XCTAssertEqual(calls.pauseCount, 1)
        XCTAssertEqual(calls.resumeCount, 1)
        XCTAssertEqual(calls.endCount, 2)
    }
}

private extension SttSessionTests {
    static func makeSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
    }
}

private struct RecordingCalls: Equatable, Sendable {
    var startCount: Int
    var endCount: Int
    var pauseCount: Int
    var resumeCount: Int
}

private final actor RecordingSttCapability: SttCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startCount = 0
    private var endCount = 0
    private var pauseCount = 0
    private var resumeCount = 0

    func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        startCount += 1
    }

    func endTranscribe() async {
        endCount += 1
    }

    func pauseTranscribe() async throws {
        pauseCount += 1
    }

    func resumeTranscribe() async throws {
        resumeCount += 1
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func calls() -> RecordingCalls {
        RecordingCalls(
            startCount: startCount,
            endCount: endCount,
            pauseCount: pauseCount,
            resumeCount: resumeCount
        )
    }
}

private final actor StreamingRecordingSttCapability: SttCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation
    private var startCount = 0
    private var endCount = 0
    private var pauseCount = 0
    private var resumeCount = 0

    init() {
        let streamPair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = streamPair.stream
        continuation = streamPair.continuation
    }

    func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        startCount += 1
    }

    func endTranscribe() async {
        endCount += 1
    }

    func pauseTranscribe() async throws {
        pauseCount += 1
    }

    func resumeTranscribe() async throws {
        resumeCount += 1
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        eventsStream
    }

    func emit(_ event: SttSessionEvent) {
        continuation.yield(event)
    }

    func calls() -> RecordingCalls {
        RecordingCalls(
            startCount: startCount,
            endCount: endCount,
            pauseCount: pauseCount,
            resumeCount: resumeCount
        )
    }
}
