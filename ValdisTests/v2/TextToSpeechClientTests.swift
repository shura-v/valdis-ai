@testable import Valdis
import Foundation
import XCTest

final class TextToSpeechClientTests: XCTestCase {
    func testSpeakPreservesDisconnectAppError() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: ""
        )
        let state = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let capability = TestRuntimeTtsCapability()
        let session = TtsSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let sessions = CapabilitySessionsClient(
            current: { capability in
                capability == .tts ? state : nil
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { body in
                try await body(session, state)
            },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: {}
        )

        let client = TextToSpeechClient.live(capabilitySessions: sessions)
        try await client.prepare(provider.id, "voice-1", TTSParams(voiceID: "voice-1"))
        let stream = try await client.speak("Hello")

        let expectedError = AppError(code: .session(.providerChanged(.tts)))
        capability.send(
            .disconnected(
                RealtimeSessionDisconnection(
                    reason: "provider changed",
                    willRetry: false,
                    appError: expectedError
                )
            )
        )

        var iterator = stream.makeAsyncIterator()
        guard case let .failed(_, error)? = await iterator.next() else {
            XCTFail("Expected failed TTS event")
            return
        }
        XCTAssertEqual(error, expectedError)
    }

    func testSupportsPauseReflectsCapabilitySupport() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let state = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let capability = TestRuntimeTtsCapability(supportsPause: false)
        let session = TtsSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let sessions = CapabilitySessionsClient(
            current: { capability in
                capability == .tts ? state : nil
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { body in
                try await body(session, state)
            },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: {}
        )

        let client = TextToSpeechClient.live(capabilitySessions: sessions)
        let supportsPause = await client.supportsPause()

        XCTAssertFalse(supportsPause)
    }
}

private final class TestRuntimeTtsCapability: TtsCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var supportsPause: Bool { supportsPauseValue }
    func supportedLanguages() async -> [String]? { nil }

    private let stream: AsyncStream<TtsSessionEvent>
    private let continuation: AsyncStream<TtsSessionEvent>.Continuation
    private let supportsPauseValue: Bool

    init(supportsPause: Bool = true) {
        self.supportsPauseValue = supportsPause
        let pair = AsyncStream<TtsSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        _ = request
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        _ = request
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        _ = cancellation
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
}
