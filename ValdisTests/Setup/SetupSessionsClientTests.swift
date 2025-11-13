import ComposableArchitecture
import XCTest
@testable import Valdis

final class SetupSessionsClientTests: XCTestCase {
    func testRunListModelsSuccess() async throws {
        let inventoryUpdates = LockIsolated<[(Capability, [CapabilityInventoryItem]) ]>([])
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
        let capability = TestLlmCapability(models: ["phi", "llama"])
        let session = LlmSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy()
        )
        let state = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let client = SetupSessionsClient.live(
            capabilitySessions: .capturing(
                current: { _ in state },
                withLlmSession: { body in try await body(session) },
                updateInventory: { capability, inventory in
                    inventoryUpdates.withValue { $0.append((capability, inventory)) }
                }
            ),
            sessionPolicy: SessionPolicy()
        )

        let models = try await client.runListModels(false)
        XCTAssertEqual(
            models.sorted(by: { $0.id < $1.id }),
            ["llama", "phi"].map { CapabilityInventoryItem.llmModel(id: $0) }
        )
        XCTAssertEqual(inventoryUpdates.value.count, 1)
        let update = inventoryUpdates.value.first
        XCTAssertEqual(update?.0, .llm)
        XCTAssertEqual(update?.1, models)
    }

    func testRunListVoicesInvalidatesCache() async throws {
        let inventoryUpdates = LockIsolated<[(Capability, [CapabilityInventoryItem]) ]>([])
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
        let capability = TestTtsCapability(voices: [TTSVoice(id: "ava", name: "Ava", language: "en-US")])
        let session = TtsSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy()
        )
        let state = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let voicesStub = AppleVoicesStub()
        let client = SetupSessionsClient.live(
            capabilitySessions: .capturing(
                current: { capability in capability == .tts ? state : nil },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { body in try await body(session) },
                updateInventory: { capability, inventory in
                    inventoryUpdates.withValue { $0.append((capability, inventory)) }
                }
            ),
            sessionPolicy: SessionPolicy(),
            appleVoices: .init(invalidateVoiceCache: { await voicesStub.invalidate() })
        )

        let voices = try await client.runListVoices()
        XCTAssertEqual(
            voices,
            [CapabilityInventoryItem.ttsVoice(TTSVoice(id: "ava", name: "Ava", language: "en-US"))]
        )
        let callCount = await voicesStub.callCount()
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(inventoryUpdates.value.count, 1)
        let update = inventoryUpdates.value.first
        XCTAssertEqual(update?.0, .tts)
        XCTAssertEqual(update?.1, voices)
    }

    func testRunLoadModelSupportUpdatesInventory() async throws {
        let inventoryUpdates = LockIsolated<[(Capability, [CapabilityInventoryItem]) ]>([])
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "http://localhost:9000",
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "large"])
        let capability = TestSttCapability(support: support)
        let session = SttSession(
            snapshot: provider,
            capability: capability,
            policy: SessionPolicy()
        )
        let state = SessionState(
            capability: .stt,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let client = SetupSessionsClient.live(
            capabilitySessions: .capturing(
                current: { capability in capability == .stt ? state : nil },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(session) },
                withTtsSession: { _ in },
                updateInventory: { capability, inventory in
                    inventoryUpdates.withValue { $0.append((capability, inventory)) }
                }
            ),
            sessionPolicy: SessionPolicy()
        )

        let loadedSupport = try await client.runLoadModelSupport()
        XCTAssertEqual(loadedSupport, support)
        XCTAssertEqual(inventoryUpdates.value.count, 1)
        let update = inventoryUpdates.value.first
        XCTAssertEqual(update?.0, .stt)
        XCTAssertEqual(
            update?.1,
            support.supportedModels.map {
                CapabilityInventoryItem.sttModel(
                    id: $0,
                    isDefault: $0 == support.defaultModel
                )
            }
        )
    }
}

private final class TestLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [String]

    init(models: [String]) {
        self.models = models
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        _ = request
        return models
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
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
        withLlmSession: @escaping @Sendable (@Sendable (LlmSession) async throws -> Void) async throws -> Void,
        withSttSession: @escaping @Sendable (@Sendable (SttSession) async throws -> Void) async throws -> Void = { _ in },
        withTtsSession: @escaping @Sendable (@Sendable (TtsSession) async throws -> Void) async throws -> Void = { _ in },
        updateInventory: @escaping @Sendable (Capability, [CapabilityInventoryItem]) async -> Void = { _, _ in },
        refreshInventory: @escaping @Sendable (Capability) async -> Void = { _ in },
        withHistorySession: @escaping @Sendable (@Sendable (HistorySession) async -> Void) async -> Void = { _ in },
        historySessionSnapshot: @escaping @Sendable () async -> HistorySession? = { nil }
    ) -> CapabilitySessionsClient {
        CapabilitySessionsClient(
            current: current,
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { body in
                guard let state = await current(.llm) else {
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
                }
                try await withLlmSession { session in
                    try await body(session, state)
                }
            },
            withSttSession: { body in
                guard let state = await current(.stt) else {
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
                }
                try await withSttSession { session in
                    try await body(session, state)
                }
            },
            withTtsSession: { body in
                guard let state = await current(.tts) else {
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
                }
                try await withTtsSession { session in
                    try await body(session, state)
                }
            },
            withHistorySession: withHistorySession,
            historySessionSnapshot: historySessionSnapshot,
            reset: { _ in },
            updateInventory: updateInventory,
            refreshInventory: refreshInventory
        )
    }
}

private final class TestSttCapability: SttCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }

    private let support: STTModelSupport
    private let stream: AsyncStream<SttSessionEvent>
    private let continuation: AsyncStream<SttSessionEvent>.Continuation

    init(support: STTModelSupport) {
        self.support = support
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    func listModels(_ request: SttModelListRequest) async throws {
        continuation.yield(
            .modelSupportResponse(
                SttModelSupportResponseEvent(
                    requestID: request.requestID,
                    support: support
                )
            )
        )
        continuation.finish()
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {}

    func endTranscribe(transcriptionID: UUID) async throws {}

    func events() -> AsyncStream<SttSessionEvent> {
        stream
    }
}
