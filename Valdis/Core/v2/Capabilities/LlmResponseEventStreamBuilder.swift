import Foundation

struct LlmResponseEventStreamBuilder: Sendable {
    struct ResponsePayload: Sendable {
        let text: String
        let attachmentIDs: [UUID]

        init(text: String, attachmentIDs: [UUID] = []) {
            self.text = text
            self.attachmentIDs = attachmentIDs
        }
    }

    typealias ResponseTextProvider = @Sendable (
        _ request: LlmInferenceRequest,
        _ promptEnvelope: PromptEnvelope
    ) async throws -> ResponsePayload
    typealias ErrorPayloadProvider = @Sendable (_ error: Error) -> RealtimeErrorPayload

    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let nextSequence: @Sendable (UUID) async -> Int
    private let responseTextProvider: ResponseTextProvider
    private let errorPayloadProvider: ErrorPayloadProvider

    init(
        dateProvider: @escaping @Sendable () -> Date,
        uuidProvider: @escaping @Sendable () -> UUID,
        nextSequence: @escaping @Sendable (UUID) async -> Int,
        responseTextProvider: @escaping ResponseTextProvider,
        errorPayloadProvider: @escaping ErrorPayloadProvider
    ) {
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.nextSequence = nextSequence
        self.responseTextProvider = responseTextProvider
        self.errorPayloadProvider = errorPayloadProvider
    }

    func streamResponseEvents(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> { () async -> Void in
                do {
                    let payload = try await responseTextProvider(request, promptEnvelope)
                    let now = dateProvider()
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
                    continuation.yield(.conversationItemAdded(message))
                    let completed = ConversationResponseCompletedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: now
                    )
                    continuation.yield(.responseCompleted(completed))
                } catch is CancellationError {
                    let cancelled = ConversationResponseCancelledEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: dateProvider()
                    )
                    continuation.yield(.responseCancelled(cancelled))
                } catch {
                    let failure = ConversationResponseFailedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        error: errorPayloadProvider(error),
                        updatedAt: dateProvider()
                    )
                    continuation.yield(.responseFailed(failure))
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
