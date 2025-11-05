import XCTest
@testable import Valdis

final class SetupSessionsClientTests: XCTestCase {
    func testRunListModelsSuccess() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434",
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let descriptor = makeDescriptor(from: provider)
        let capability = TestLlmCapability(models: ["phi", "llama"])
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy()
        )
        let connectionID = UUID()
        let state = SessionState(
            capability: .llm,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        let client = SetupSessionsClient.live(
            capabilitySessions: .capturing(
                current: { _ in state },
                withLlmSession: { _, body in await body(session) }
            ),
            sessionPolicy: SessionPolicy()
        )

        let models = try await client.runListModels(provider, false)
        XCTAssertEqual(models.sorted(), ["llama", "phi"])
    }

    func testRunListVoicesForceRefreshInvalidatesCache() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple TTS",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let descriptor = makeDescriptor(from: provider)
        let capability = TestTtsCapability(voices: [TTSVoice(id: "ava", name: "Ava", language: "en-US")])
        let session = TtsSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy()
        )
        let connectionID = UUID()
        let state = SessionState(
            capability: .tts,
            connectionId: connectionID,
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        let voicesStub = AppleVoicesStub()
        let client = SetupSessionsClient.live(
            capabilitySessions: .capturing(
                current: { capability in capability == .tts ? state : nil },
                withLlmSession: { _, _ in },
                withSttSession: { _, _ in },
                withTtsSession: { _, body in await body(session) }
            ),
            sessionPolicy: SessionPolicy(),
            appleVoices: .init(invalidateVoiceCache: { await voicesStub.invalidate() })
        )

        let voices = try await client.runListVoices(provider, true)
        XCTAssertEqual(voices, [TTSVoice(id: "ava", name: "Ava", language: "en-US")])
        let callCount = await voicesStub.callCount()
        XCTAssertEqual(callCount, 1)
    }
}

// MARK: - Helpers

private func makeDescriptor(from snapshot: ProviderSnapshot) -> ProviderDescriptor {
    ProviderDescriptor(
        id: snapshot.id,
        kind: snapshot.kind,
        baseURL: snapshot.baseURL,
        keychainRef: snapshot.keychainRef,
        credentials: nil,
        authKind: snapshot.authKind
    )
}

private final class TestLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [String]
    private let stream: AsyncStream<LlmSessionEvent>
    private let continuation: AsyncStream<LlmSessionEvent>.Continuation

    init(models: [String]) {
        self.models = models
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    func listModels(_ request: LlmModelListRequest) async throws {
        continuation.yield(
            .providerTagsResponse(
                ProviderTagsResponseEvent(
                    requestID: request.requestID.uuidString,
                    models: models.map { .init(id: $0) }
                )
            )
        )
        continuation.finish()
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {}
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}

    nonisolated func events() -> AsyncStream<LlmSessionEvent> {
        stream
    }
}

private final class TestTtsCapability: TtsCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private let voices: [TTSVoice]
    private let stream: AsyncStream<TtsSessionEvent>
    private let continuation: AsyncStream<TtsSessionEvent>.Continuation

    init(voices: [TTSVoice]) {
        self.voices = voices
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        continuation.yield(
            .voiceListResponse(
                TtsVoiceListResponseEvent(
                    requestID: request.requestID,
                    voices: voices
                )
            )
        )
        continuation.finish()
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}

    nonisolated func events() -> AsyncStream<TtsSessionEvent> {
        stream
    }
}

private actor AppleVoicesStub {
    private var calls = 0

    func invalidate() {
        calls += 1
    }

    func callCount() -> Int {
        calls
    }
}

private extension CapabilitySessionsClient {
    static func capturing(
        current: @escaping @Sendable (Capability) async -> SessionState?,
        withLlmSession: @escaping @Sendable (UUID?, @Sendable (LlmSession) async -> Void) async -> Void,
        withSttSession: @escaping @Sendable (UUID?, @Sendable (SttSession) async -> Void) async -> Void = { _, _ in },
        withTtsSession: @escaping @Sendable (UUID?, @Sendable (TtsSession) async -> Void) async -> Void = { _, _ in }
    ) -> CapabilitySessionsClient {
        CapabilitySessionsClient(
            current: current,
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withLlmSession: withLlmSession,
            withSttSession: withSttSession,
            withTtsSession: withTtsSession,
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )
    }
}
