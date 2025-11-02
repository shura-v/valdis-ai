import XCTest
@testable import Valdis

final class CapabilitySessionRegistryTests: XCTestCase {
    func testUpdateSelectionCreatesSessionsOncePerCapability() async throws {
        let llmRecorder = InvocationRecorder<ProviderDescriptor>()
        let sttRecorder = InvocationRecorder<ProviderDescriptor>()
        let ttsRecorder = InvocationRecorder<ProviderDescriptor>()

        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await llmRecorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: SttCapabilityFactory { descriptor in
                await sttRecorder.record(descriptor)
                return TestSttCapability()
            },
            ttsFactory: TtsCapabilityFactory { descriptor in
                await ttsRecorder.record(descriptor)
                return TestTtsCapability()
            },
            policy: policy
        )

        let selection = CapabilitySessionSelection(
            llm: ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local"),
            stt: ProviderDescriptor(id: UUID(), kind: .whisper),
            tts: ProviderDescriptor(id: UUID(), kind: .apple)
        )

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        try await registry.updateSelection(selection)

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)

        _ = try await registry.llmSession()
        _ = try await registry.sttSession()
        _ = try await registry.ttsSession()

        await assertRecorderCount(llmRecorder, equals: 1)
        await assertRecorderCount(sttRecorder, equals: 1)
        await assertRecorderCount(ttsRecorder, equals: 1)
    }

    func testClearingSelectionResetsCapability() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: descriptor))
        await assertRecorderCount(recorder, equals: 1)

        _ = try await registry.llmSession()

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        do {
            _ = try await registry.llmSession()
            XCTFail("Expected llmSession() to throw when selection is cleared")
        } catch let error as CapabilitySessionRegistryError {
            XCTAssertEqual(error, .capabilityNotConfigured(.llm))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChangingDescriptorRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        let first = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let second = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.backup")

        try await registry.updateSelection(CapabilitySessionSelection(llm: first))
        await assertRecorderCount(recorder, equals: 1)

        try await registry.updateSelection(CapabilitySessionSelection(llm: second))
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, first)
        XCTAssertEqual(values.last, second)
    }

    func testResetAfterFailureRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: descriptor))

        await assertRecorderCount(recorder, equals: 1)

        _ = try await registry.llmSession()

        await registry.reset(capability: .llm)

        _ = try await registry.llmSession()

        await assertRecorderCount(recorder, equals: 2)
        let recordedDescriptors = await recorder.values()
        XCTAssertEqual(recordedDescriptors.last, descriptor)
    }

    func testMultipleResetsRecreateSessionEachTime() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { descriptor in
                await recorder.record(descriptor)
                return TestLlmCapability()
            },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        try await registry.updateSelection(CapabilitySessionSelection(llm: descriptor))

        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 1)

        await registry.reset(capability: .llm)
        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 2)

        await registry.reset(capability: .llm)
        _ = try await registry.llmSession()
        await assertRecorderCount(recorder, equals: 3)

        let descriptors = await recorder.values()
        XCTAssertEqual(descriptors.count, 3)
        XCTAssertTrue(descriptors.allSatisfy { $0 == descriptor })
    }

    func testEventsEmitDescriptorChangesAndDisconnects() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in TestLlmCapability() },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        var iterator = await registry.events().makeAsyncIterator()

        let initialLLM = await iterator.next()
        let initialSTT = await iterator.next()
        let initialTTS = await iterator.next()

        XCTAssertEqual(initialLLM, .activeDescriptorChanged(capability: .llm, descriptor: nil))
        XCTAssertEqual(initialSTT, .activeDescriptorChanged(capability: .stt, descriptor: nil))
        XCTAssertEqual(initialTTS, .activeDescriptorChanged(capability: .tts, descriptor: nil))

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "http://ollama.local"
        )
        try await registry.updateSelection(CapabilitySessionSelection(llm: descriptor))

        let activated = await iterator.next()
        XCTAssertEqual(activated, .activeDescriptorChanged(capability: .llm, descriptor: descriptor))

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        let willDisconnect = await iterator.next()
        let cleared = await iterator.next()

        XCTAssertEqual(
            willDisconnect,
            .willDisconnect(
                capability: .llm,
                descriptor: descriptor,
                reason: .selectionChanged
            )
        )
        XCTAssertEqual(cleared, .activeDescriptorChanged(capability: .llm, descriptor: nil))
    }

    func testResetPublishesBeforeDisconnectEvent() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = SessionRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: LlmCapabilityFactory { _ in TestLlmCapability() },
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            policy: policy
        )

        var iterator = await registry.events().makeAsyncIterator()
        _ = await iterator.next()
        _ = await iterator.next()
        _ = await iterator.next()

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "https://ollama.local"
        )

        try await registry.updateSelection(CapabilitySessionSelection(llm: descriptor))

        let activated = await iterator.next()
        XCTAssertEqual(activated, .activeDescriptorChanged(capability: .llm, descriptor: descriptor))

        await registry.reset(capability: .llm)

        let willDisconnect = await iterator.next()
        XCTAssertEqual(
            willDisconnect,
            .willDisconnect(
                capability: .llm,
                descriptor: descriptor,
                reason: .explicitReset
            )
        )

        _ = try await registry.llmSession()

        let reactivated = await iterator.next()
        XCTAssertEqual(
            reactivated,
            .activeDescriptorChanged(capability: .llm, descriptor: descriptor)
        )
    }

    private func assertRecorderCount<Value: Sendable>(
        _ recorder: InvocationRecorder<Value>,
        equals expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let count = await recorder.count()
        XCTAssertEqual(count, expected, file: file, line: line)
    }
}

private actor InvocationRecorder<Value: Sendable> {
    private var storage: [Value] = []

    func record(_ value: Value) {
        storage.append(value)
    }

    func count() -> Int {
        storage.count
    }

    func values() -> [Value] {
        storage
    }
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws {}
    func createResponse(_ request: LlmInferenceRequest) async throws {}
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private struct TestSttCapability: SttCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: SttModelListRequest) async throws {}
    func startTranscribe(_ request: SttTranscriptionRequest) async throws {}
    func endTranscribe(transcriptionID: UUID) async throws {}
    func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private struct TestTtsCapability: TtsCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: TtsModelListRequest) async throws {}
    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}
    func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
