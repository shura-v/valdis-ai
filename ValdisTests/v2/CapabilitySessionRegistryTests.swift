import XCTest
@testable import Valdis

final class CapabilitySessionRegistryTests: XCTestCase {
    func testUpdateSelectionCreatesSessionsOncePerCapability() async throws {
        let llmRecorder = InvocationRecorder<ProviderDescriptor>()
        let sttRecorder = InvocationRecorder<ProviderDescriptor>()
        let ttsRecorder = InvocationRecorder<ProviderDescriptor>()

        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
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

        let llmDescriptor = ProviderDescriptor(id: UUID(), kind: .ollama, baseURL: "http://ollama.local")
        let sttDescriptor = ProviderDescriptor(id: UUID(), kind: .whisper)
        let ttsDescriptor = ProviderDescriptor(id: UUID(), kind: .apple)

        let selection = CapabilitySessionSelection(
            llm: makeSnapshot(from: llmDescriptor, capability: .llm),
            stt: makeSnapshot(from: sttDescriptor, capability: .stt),
            tts: makeSnapshot(from: ttsDescriptor, capability: .tts)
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
        let sessionRegistry = CapabilitySessionStateRegistry()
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
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))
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
        let sessionRegistry = CapabilitySessionStateRegistry()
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
        let firstSnapshot = makeSnapshot(from: first, capability: .llm)
        let secondSnapshot = makeSnapshot(from: second, capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: firstSnapshot))
        await assertRecorderCount(recorder, equals: 1)

        try await registry.updateSelection(CapabilitySessionSelection(llm: secondSnapshot))
        await assertRecorderCount(recorder, equals: 2)

        let values = await recorder.values()
        XCTAssertEqual(values.first, first)
        XCTAssertEqual(values.last, second)
    }

    func testResetAfterFailureRecreatesSession() async throws {
        let recorder = InvocationRecorder<ProviderDescriptor>()
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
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
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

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
        let sessionRegistry = CapabilitySessionStateRegistry()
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
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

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
        let sessionRegistry = CapabilitySessionStateRegistry()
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

        XCTAssertEqual(initialLLM, .activeProviderChanged(capability: .llm, provider: nil))
        XCTAssertEqual(initialSTT, .activeProviderChanged(capability: .stt, provider: nil))
        XCTAssertEqual(initialTTS, .activeProviderChanged(capability: .tts, provider: nil))

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .ollama,
            baseURL: "http://ollama.local"
        )
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        let activated = await iterator.next()
        XCTAssertEqual(activated, .activeProviderChanged(capability: .llm, provider: snapshot))

        try await registry.updateSelection(CapabilitySessionSelection(llm: nil))

        let willDisconnect = await iterator.next()
        let cleared = await iterator.next()

        XCTAssertEqual(
            willDisconnect,
            .willDisconnect(
                capability: .llm,
                provider: snapshot,
                reason: .selectionChanged
            )
        )
        XCTAssertEqual(cleared, .activeProviderChanged(capability: .llm, provider: nil))
    }

    func testResetPublishesBeforeDisconnectEvent() async throws {
        let policy = SessionPolicy()
        let sessionRegistry = CapabilitySessionStateRegistry()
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
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)

        try await registry.updateSelection(CapabilitySessionSelection(llm: snapshot))

        let activated = await iterator.next()
        XCTAssertEqual(activated, .activeProviderChanged(capability: .llm, provider: snapshot))

        await registry.reset(capability: .llm)

        let willDisconnect = await iterator.next()
        XCTAssertEqual(
            willDisconnect,
            .willDisconnect(
                capability: .llm,
                provider: snapshot,
                reason: .explicitReset
            )
        )

        let cleared = await iterator.next()
        XCTAssertEqual(cleared, .activeProviderChanged(capability: .llm, provider: nil))

        _ = try await registry.llmSession()

        let reactivated = await iterator.next()
        XCTAssertEqual(
            reactivated,
            .activeProviderChanged(capability: .llm, provider: snapshot)
        )
    }

    private func assertRecorderCount<Value: Sendable>(
        _ recorder: InvocationRecorder<Value>,
        equals expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        await Task.yield()
        let count = await recorder.count()
        XCTAssertEqual(count, expected, file: file, line: line)
    }
}

private func makeSnapshot(
    from descriptor: ProviderDescriptor,
    capability: Capability,
    label: String? = nil,
    updatedAt: Date = Date(timeIntervalSince1970: 0)
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: descriptor.id,
        capability: capability,
        kind: descriptor.kind,
        label: label ?? descriptor.kind.label,
        baseURL: descriptor.baseURL,
        authKind: descriptor.authKind,
        keychainRef: descriptor.keychainRef,
        updatedAt: updatedAt
    )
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
