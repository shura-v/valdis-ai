import XCTest
import Vapor
@testable import Valdis

let localFacetFixedDate = Date(timeIntervalSince1970: 1_700_000_000)

func makeProviderSnapshot(
    id: UUID = UUID(),
    kind: ProviderKind = .ollama,
    baseURL: String = "http://localhost"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: "Test Provider",
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "kc.test",
        updatedAt: localFacetFixedDate
    )
}

func makeSessionState(
    provider: ProviderSnapshot,
    phase: SessionPhase = .connected
) -> SessionState {
    SessionState(
        capability: .llm,
        provider: provider,
        phase: phase,
        failure: nil
    )
}

func makeInferenceSessionsStub(session: SessionState) -> InferenceSessionsClient {
    InferenceSessionsClient(
        current: { capability in
            capability == .llm ? session : nil
        },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        withSession: { capability, body in
            guard capability == .llm else { return }
            try await body(makeTestLlmSession(for: session), session)
        },
        runInferenceEvents: { command in
            AsyncStream { continuation in
                continuation.yield(
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: command.request.conversationID,
                            responseID: command.request.responseID,
                            updatedAt: Date()
                        )
                    )
                )
                continuation.finish()
            }
        },
        resumeInferenceEvents: { command in
            AsyncStream { continuation in
                continuation.yield(
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: command.request.conversationID,
                            responseID: command.request.responseID,
                            updatedAt: Date()
                        )
                    )
                )
                continuation.finish()
            }
        },
        cancelInference: { _ in }
    )
}

func makeTestLlmSession(for state: SessionState) -> LlmSession {
    let provider = state.provider ?? makeProviderSnapshot()
    return LlmSession(
        snapshot: provider,
        capability: LocalMessageFacetTestLlmCapability(),
        policy: SessionPolicy()
    )
}

actor ReconnectLeaseSource {
    private var states: [SessionState]
    private var failuresRemaining: Int
    private let fallbackState: SessionState

    init(states: [SessionState], failures: Int) {
        self.states = states
        self.failuresRemaining = failures
        self.fallbackState = states.first ?? makeSessionState(
            provider: makeProviderSnapshot(),
            phase: .connecting
        )
    }

    func nextSession() throws -> (LlmSession, SessionState) {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw AppError.inferenceSessionUnavailable(fallbackState, capability: .llm)
        }

        guard states.isEmpty == false else {
            throw AppError.inferenceSessionUnavailable(fallbackState, capability: .llm)
        }

        let state = states.removeFirst()
        return (makeTestLlmSession(for: state), state)
    }
}

struct LocalMessageFacetTestLlmCapability: LlmCapability {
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

actor InferenceRunnerStub: InferenceRunning {
    private(set) var recorded: [InferenceRequest] = []
    private let events: [InferenceEvent]

    init(events: [InferenceEvent] = []) {
        self.events = events
    }

    func run(_ request: InferenceRequest, lifecycleHandler: (any InferenceResponseLifecycleHandling)?) async throws {
        let events = try await runEvents(request)
        if let responseID = request.responseID {
            await lifecycleHandler?.consume(events: events, request: request, responseId: responseID)
        }
    }

    func runEvents(_ request: InferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        recorded.append(request)
        let events = self.events
        return AsyncStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    func recordedRequests() -> [InferenceRequest] {
        recorded
    }
}

actor ThrowingInferenceRunner: InferenceRunning {
    private let error: AppError

    init(error: AppError) {
        self.error = error
    }

    func run(_ request: InferenceRequest, lifecycleHandler: (any InferenceResponseLifecycleHandling)?) async throws {
        _ = request
        throw error
    }

    func runEvents(_ request: InferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        throw error
    }
}

actor HangingInferenceRunner: InferenceRunning {
    private var recordedRequests: [InferenceRequest] = []
    private let startedPair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private var finishContinuation: CheckedContinuation<Void, Never>?

    func run(_ request: InferenceRequest, lifecycleHandler: (any InferenceResponseLifecycleHandling)?) async throws {
        recordedRequests.append(request)
        startedPair.continuation.yield(())
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
        }
    }

    func runEvents(_ request: InferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        recordedRequests.append(request)
        let startedContinuation = startedPair.continuation
        return AsyncStream { continuation in
            let task = Task {
                startedContinuation.yield(())
                await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                    finishContinuation = resume
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func waitForRun() async {
        var iterator = startedPair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func finish() async {
        finishContinuation?.resume()
        finishContinuation = nil
    }
}


actor InferenceCancellationRecorder {
    private var recorded: [InferenceCancellation] = []

    func record(_ cancellation: InferenceCancellation) {
        recorded.append(cancellation)
    }

    func values() -> [InferenceCancellation] {
        recorded
    }
}

actor TestEventEmitter: RealtimeEventEmitting {
    private let beforeMessageCreated: @Sendable (MessageDTO) async -> Void
    private let beforeMessageUpdated: @Sendable (MessageDTO) async -> Void
    private let receiver: ServerBackedMessageFacet?
    private let beforeConversationStateChanged: @Sendable () async -> Void

    init(
        beforeMessageCreated: @escaping @Sendable (MessageDTO) async -> Void = { _ in },
        beforeMessageUpdated: @escaping @Sendable (MessageDTO) async -> Void = { _ in },
        receiver: ServerBackedMessageFacet? = nil,
        beforeConversationStateChanged: @escaping @Sendable () async -> Void = {}
    ) {
        self.beforeMessageCreated = beforeMessageCreated
        self.beforeMessageUpdated = beforeMessageUpdated
        self.receiver = receiver
        self.beforeConversationStateChanged = beforeConversationStateChanged
    }

    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []
    private(set) var errors: [String] = []

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        await beforeMessageCreated(dto)
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        await beforeMessageUpdated(dto)
        createdMessages.append(dto)
    }

    func sendConversationDeleted(conversationId: UUID) async {
        await receiver?.handleConversationDeleted(.init(conversationID: conversationId))
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {
        if let updated = event as? ConversationUpdatedEvent {
            await beforeConversationStateChanged()
            stateChanges.append(updated.conversation)
            await receiver?.handleConversationUpdated(updated)
        }
        if let created = event as? ConversationCreatedEvent, let dto = created.conversation {
            stateChanges.append(dto)
        }
    }

    func sendError(
        appError: AppError,
        ws _: WebSocket?,
        conversationId _: UUID?,
        requestId _: String?,
        fallbackDetails _: [String: String]
    ) async {
        errors.append(appError.userFacingMessage)
    }
}
