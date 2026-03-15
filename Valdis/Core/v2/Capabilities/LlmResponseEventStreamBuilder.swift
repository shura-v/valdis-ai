import Foundation

struct LlmResponseEventStreamBuilder: Sendable {
    struct CompletedPayload: Sendable {
        let text: String
        let attachmentIDs: [UUID]

        init(text: String, attachmentIDs: [UUID] = []) {
            self.text = text
            self.attachmentIDs = attachmentIDs
        }
    }

    struct ToolCallPayload: Sendable {
        let toolCallID: UUID
        let providerToolCallID: String
        let toolName: String
        let arguments: JSONValue
        let phase: InferenceToolCallPhase
        let detail: String?

        init(
            toolCallID: UUID,
            providerToolCallID: String = "",
            toolName: String,
            arguments: JSONValue = .object([:]),
            phase: InferenceToolCallPhase,
            detail: String? = nil
        ) {
            self.toolCallID = toolCallID
            self.providerToolCallID = providerToolCallID
            self.toolName = toolName
            self.arguments = arguments
            self.phase = phase
            self.detail = detail
        }
    }

    enum ProviderStepResult: Sendable {
        case textDelta(String)
        case toolCall(ToolCallPayload)
        case completed(CompletedPayload)
        case failed(RealtimeErrorPayload)
        case cancelled
    }

    typealias ProviderStepProvider = @Sendable (
        _ request: LlmInferenceRequest,
        _ promptEnvelope: PromptEnvelope
    ) async throws -> AsyncStream<ProviderStepResult>
    typealias ErrorPayloadProvider = @Sendable (_ error: Error) -> RealtimeErrorPayload

    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let nextSequence: @Sendable (UUID) async -> Int
    private let providerStepProvider: ProviderStepProvider
    private let errorPayloadProvider: ErrorPayloadProvider

    init(
        dateProvider: @escaping @Sendable () -> Date,
        uuidProvider: @escaping @Sendable () -> UUID,
        nextSequence: @escaping @Sendable (UUID) async -> Int,
        providerStepProvider: @escaping ProviderStepProvider,
        errorPayloadProvider: @escaping ErrorPayloadProvider
    ) {
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.nextSequence = nextSequence
        self.providerStepProvider = providerStepProvider
        self.errorPayloadProvider = errorPayloadProvider
    }

    func streamResponseEvents(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) -> AsyncStream<InferenceEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> { () async -> Void in
                do {
                    let providerEvents = try await providerStepProvider(request, promptEnvelope)
                    for await providerEvent in providerEvents {
                        let now = dateProvider()
                        switch providerEvent {
                        case let .textDelta(text):
                            continuation.yield(
                                .textDelta(
                                    InferenceTextDeltaEvent(
                                        conversationID: request.conversationID,
                                        responseID: request.responseID,
                                        text: text,
                                        updatedAt: now
                                    )
                                )
                            )

                        case let .toolCall(payload):
                            continuation.yield(
                                .toolCall(
                                    InferenceToolCallEvent(
                                        conversationID: request.conversationID,
                                        responseID: request.responseID,
                                        toolCallID: payload.toolCallID,
                                        providerToolCallID: payload.providerToolCallID,
                                        toolName: payload.toolName,
                                        arguments: payload.arguments,
                                        phase: payload.phase,
                                        detail: payload.detail,
                                        updatedAt: now
                                    )
                                )
                            )

                        case let .completed(payload):
                            let messageID = uuidProvider()
                            let seq = await nextSequence(request.conversationID)
                            let message = ConversationItemAddedEvent(
                                conversationID: request.conversationID,
                                messageID: messageID,
                                seq: seq,
                                role: .assistant,
                                text: payload.text,
                                attachmentIDs: payload.attachmentIDs,
                                createdAt: now,
                                updatedAt: now,
                                isDeleted: false
                            )
                            let completed = ConversationResponseCompletedEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                updatedAt: now
                            )
                            continuation.yield(.completed(message: message, completion: completed))

                        case let .failed(payload):
                            continuation.yield(
                                .failed(
                                    ConversationResponseFailedEvent(
                                        conversationID: request.conversationID,
                                        responseID: request.responseID,
                                        error: payload,
                                        updatedAt: now
                                    )
                                )
                            )

                        case .cancelled:
                            continuation.yield(
                                .cancelled(
                                    ConversationResponseCancelledEvent(
                                        conversationID: request.conversationID,
                                        responseID: request.responseID,
                                        updatedAt: now
                                    )
                                )
                            )
                        }
                    }
                } catch is CancellationError {
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                updatedAt: dateProvider()
                            )
                        )
                    )
                } catch {
                    continuation.yield(
                        .failed(
                            ConversationResponseFailedEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                error: errorPayloadProvider(error),
                                updatedAt: dateProvider()
                            )
                        )
                    )
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
