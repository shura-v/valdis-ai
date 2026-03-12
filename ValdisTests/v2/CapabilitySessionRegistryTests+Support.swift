import XCTest
@testable import Valdis

extension CapabilitySessionRegistryTests {
    func assertRecorderCount<Value: Sendable>(
        _ recorder: InvocationRecorder<Value>,
        equals expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let matched = await waitUntil(timeout: 0.1, pollInterval: 10_000_000) {
            await recorder.count() == expected
        }
        let count = await recorder.count()
        if matched == false {
            XCTFail("Expected invocation count \(expected), got \(count)", file: file, line: line)
        } else {
            XCTAssertEqual(count, expected, file: file, line: line)
        }
    }
}

func waitUntil(
    timeout: TimeInterval,
    pollInterval: UInt64 = 20_000_000,
    condition: @escaping () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollInterval)
    }
    return await condition()
}

func waitForValue<T>(
    timeout: TimeInterval,
    pollInterval: UInt64 = 20_000_000,
    producer: @escaping () async -> T?
) async -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = await producer() {
            return value
        }
        try? await Task.sleep(nanoseconds: pollInterval)
    }
    return await producer()
}

func makeSnapshot(
    capability: Capability,
    kind: ProviderKind,
    baseURL: String = "",
    authKind: AuthKind = .none,
    keychainRef: String = "",
    credentials: String? = nil,
    label: String? = nil,
    id: UUID = UUID(),
    updatedAt: Date = Date(timeIntervalSince1970: 0)
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: capability,
        kind: kind,
        label: label ?? kind.label,
        baseURL: baseURL,
        authKind: authKind,
        keychainRef: keychainRef,
        credentials: credentials,
        updatedAt: updatedAt
    )
}

actor InvocationRecorder<Value: Sendable> {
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

    var recordedValues: [Value] {
        storage
    }
}

actor SessionStateStreamProbe {
    private var states: [SessionState] = []

    func append(_ state: SessionState) {
        states.append(state)
    }

    func count() -> Int {
        states.count
    }

    func last() -> SessionState? {
        states.last
    }
}

actor InertTransportConnection: TransportConnection {
    let policy = SessionPolicy()

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func shutdown() async {}
}



func awaitState(
    _ registry: CapabilitySessionStateRegistry,
    capability: Capability,
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    predicate: @escaping (SessionState) -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutNanoseconds) / 1_000_000_000)

    while Date() < deadline {
        let state = await registry.currentState(for: capability)
        if predicate(state) {
            return true
        }
        do {
            try await Task.sleep(nanoseconds: 50_000_000)
        } catch {
            return false
        }
    }

    return false
}

extension CapabilitySessionRegistry {
    func _testInjectLlmConnection(
        snapshot: ProviderSnapshot,
        session: LlmSession
    ) async {
        llmConnection = ConnectionEntry(
            id: UUID(),
            snapshot: snapshot,
            sessionTask: Task { session },
            session: session
        )
    }
}

final actor RecordingUnloadLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private var unloadedModels: [String] = []

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func unloadModel(_ modelID: String) async throws {
        unloadedModels.append(modelID)
    }

    func waitForUnloadCount(_ target: Int, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock().now + timeout
        while unloadedModels.count < target {
            if ContinuousClock().now >= deadline {
                return false
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    func recordedUnloads() -> [String] {
        unloadedModels
    }
}

final class CountingLlmCapability: LlmCapability, @unchecked Sendable {
    enum CountingError: Error {
        case probeFailed
    }

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    private actor Storage {
        var listModelsCount = 0
        let failureIndices: Set<Int>

        init(failureIndices: Set<Int>) {
            self.failureIndices = failureIndices
        }

        func registerCall() throws {
            listModelsCount += 1
            if failureIndices.contains(listModelsCount) {
                throw CountingError.probeFailed
            }
        }

        func currentCount() -> Int {
            listModelsCount
        }
    }

    private let storage: Storage

    init(failureIndices: Set<Int> = []) {
        storage = Storage(failureIndices: failureIndices)
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await storage.registerCall()
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func count() async -> Int {
        await storage.currentCount()
    }
}

struct StaticModelsLlmCapability: LlmCapability {
    let models: [String]

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return models.map { LlmModel(id: $0) }
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

struct FailingLlmCapability: LlmCapability {
    let error: ProviderError

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        throw error
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

final actor WarningLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [String]
    private let warning: String
    private var warnings: [UUID: String] = [:]

    init(models: [String], warning: String) {
        self.models = models
        self.warning = warning
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        warnings[request.requestID] = warning
        return models.map { LlmModel(id: $0) }
    }

    func modelListError(for requestID: UUID) async -> String? {
        warnings.removeValue(forKey: requestID)
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

actor LlmHandshakeGate {
    private var continuations: [UUID: CheckedContinuation<[String], Error>] = [:]
    private var registrationWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var registered: Set<UUID> = []

    func wait(for id: UUID) async throws -> [String] {
        registered.insert(id)
        if let waiters = registrationWaiters.removeValue(forKey: id) {
            for waiter in waiters {
                waiter.resume()
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            continuations[id] = continuation
        }
    }

    func awaitRegistration(of id: UUID) async {
        if registered.contains(id) {
            return
        }
        await withCheckedContinuation { continuation in
            registrationWaiters[id, default: []].append(continuation)
        }
    }

    func fail(id: UUID, error: Error) async {
        continuations.removeValue(forKey: id)?.resume(throwing: error)
    }
}

final class GatedFailingLlmCapability: LlmCapability, @unchecked Sendable {
    private let snapshot: ProviderSnapshot
    private let gate: LlmHandshakeGate

    init(snapshot: ProviderSnapshot, gate: LlmHandshakeGate) {
        self.snapshot = snapshot
        self.gate = gate
    }

    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        let models = try await gate.wait(for: snapshot.id)
        return models.map { LlmModel(id: $0) }
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func modelListError(for requestID: UUID) async -> String? {
        _ = requestID
        return nil
    }
}

final class InventoryReportingLlmCapability: LlmCapability, @unchecked Sendable {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    private let models: [LlmModel]

    init(models: [LlmModel]) {
        self.models = models
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return models
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

final actor FlakyLlmCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private var failuresRemaining: Int
    private var attempts: Int = 0

    init(failuresBeforeSuccess: Int) {
        self.failuresRemaining = failuresBeforeSuccess
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        attempts += 1
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw ProviderError.operationFailed("handshake failed")
        }
        return [LlmModel(id: "llama3")]
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func callCount() async -> Int {
        attempts
    }
}

final actor InventoryReportingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private let support: STTModelSupport
    private let bufferLimit: Int
    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var pending: [SttSessionEvent] = []

    init(support: STTModelSupport, bufferLimit: Int = 8) {
        self.support = support
        self.bufferLimit = bufferLimit
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try Task.checkCancellation()
        let response = SttModelSupportResponseEvent(requestID: request.requestID, support: support)
        await emit(.modelSupportResponse(response))
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        _ = request
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: SttSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }
}

struct PauseResumeCalls: Equatable, Sendable {
    var startIDs: [UUID]
    var endIDs: [UUID]
    var pauseIDs: [UUID]
    var resumeIDs: [UUID]
}

final actor PauseResumeTrackingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private let support: STTModelSupport
    private let bufferLimit: Int
    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var pending: [SttSessionEvent] = []

    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []
    private var pauseIDs: [UUID] = []
    private var resumeIDs: [UUID] = []

    init(support: STTModelSupport, bufferLimit: Int = 8) {
        self.support = support
        self.bufferLimit = bufferLimit
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        await recordListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await recordStart(id: request.transcriptionID)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        await recordEnd(id: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        await recordPause(id: transcriptionID)
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        await recordResume(id: transcriptionID)
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func recordListModels(_ request: SttModelListRequest) async {
        _ = request
        let response = SttModelSupportResponseEvent(requestID: request.requestID, support: support)
        await emit(.modelSupportResponse(response))
    }

    private func recordStart(id: UUID) {
        startIDs.append(id)
    }

    private func recordEnd(id: UUID) {
        endIDs.append(id)
    }

    private func recordPause(id: UUID) {
        pauseIDs.append(id)
    }

    private func recordResume(id: UUID) {
        resumeIDs.append(id)
    }

    private func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: SttSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }

    func calls() -> PauseResumeCalls {
        PauseResumeCalls(
            startIDs: startIDs,
            endIDs: endIDs,
            pauseIDs: pauseIDs,
            resumeIDs: resumeIDs
        )
    }
}

final actor InventoryReportingTtsCapability: TtsCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    private var voices: [TTSVoice]
    private var cachedVoices: [TTSVoice]?
    private let bufferLimit: Int
    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var pending: [TtsSessionEvent] = []

    init(voices: [TTSVoice], bufferLimit: Int = 8) {
        self.voices = voices
        self.bufferLimit = bufferLimit
    }

    func updateVoices(_ voices: [TTSVoice]) {
        self.voices = voices
    }

    func invalidateCache() {
        cachedVoices = nil
    }

    nonisolated func listModels(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        let response = TtsVoiceListResponseEvent(
            requestID: request.requestID,
            voices: await loadVoices()
        )
        await emit(.voiceListResponse(response))
    }

    nonisolated func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        _ = request
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        _ = cancellation
        throw ProviderError.capabilityUnavailable("not supported")
    }

    nonisolated func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        _ = paused
        _ = synthesisID
    }

    nonisolated func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream(bufferingPolicy: .bufferingOldest(bufferLimit)) { continuation in
            Task { await self.install(continuation: continuation) }
        }
    }

    private func install(continuation: AsyncStream<TtsSessionEvent>.Continuation) {
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.handleTermination() }
        }
        if pending.isEmpty == false {
            let buffered = pending
            pending.removeAll(keepingCapacity: true)
            for event in buffered {
                continuation.yield(event)
            }
        }
    }

    private func emit(_ event: TtsSessionEvent) async {
        if let continuation {
            continuation.yield(event)
            return
        }
        pending.append(event)
        if pending.count > bufferLimit {
            pending.removeFirst(pending.count - bufferLimit)
        }
    }

    private func handleTermination() {
        continuation = nil
    }

    private func loadVoices() -> [TTSVoice] {
        if let cachedVoices {
            return cachedVoices
        }
        cachedVoices = voices
        return voices
    }
}

struct CapabilityRegistryTestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        _ = request
        return []
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        LlmResponseResult.cancelled(
            ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: Date()
            )
        ).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }
}

struct CapabilityRegistryTestSttCapability: SttCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: SttModelListRequest) async throws {}
    func startTranscribe(_ request: SttTranscriptionRequest) async throws {}
    func endTranscribe(transcriptionID: UUID) async throws {}
    func pauseTranscribe(transcriptionID: UUID) async throws {}
    func resumeTranscribe(transcriptionID: UUID) async throws {}
    func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

struct CapabilityRegistryTestTtsCapability: TtsCapability {
    var modelProvisioning: ModelProvisioning? { nil }

    func listModels(_ request: TtsModelListRequest) async throws {}
    func startSynthesis(_ request: TtsSynthesisRequest) async throws {}
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {}
    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        _ = paused
        _ = synthesisID
    }
    func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
