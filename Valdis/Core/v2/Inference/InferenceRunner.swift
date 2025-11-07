import Foundation
import Logging

protocol InferenceRunning: Sendable {
    func run(_ request: InferenceRequest) async throws
    func cancel(conversationId: UUID) async
}

struct InferenceRequest: Equatable, Sendable {
    var session: SessionState
    var conversationId: UUID
    var prompt: String
    var model: String
    var params: LLMParams?
    var initiatingConnectionId: UUID?
    var requestID: UUID?
    var responseID: UUID?
    var replyToMessageID: UUID?

    init(
        session: SessionState,
        conversationId: UUID,
        prompt: String,
        model: String,
        params: LLMParams?,
        initiatingConnectionId: UUID?,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        replyToMessageID: UUID? = nil
    ) {
        self.session = session
        self.conversationId = conversationId
        self.prompt = prompt
        self.model = model
        self.params = params
        self.initiatingConnectionId = initiatingConnectionId
        self.requestID = requestID
        self.responseID = responseID
        self.replyToMessageID = replyToMessageID
    }
}

enum InferenceRunnerError: Error, Equatable, Sendable {
    case providerUnavailable
}

actor InferenceRunner: InferenceRunning {
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let inferenceStore: InferenceContextStore
    private let eventEmitter: any RealtimeEventEmitting
    private let dateProvider: DateProvider
    private let idGenerator: IdGenerator
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceStore: InferenceContextStore,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider,
        idGenerator: IdGenerator,
        logger: Logger = Logger(label: "Inference.Runner"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceStore = inferenceStore
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.idGenerator = idGenerator
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
    }

    func run(_ request: InferenceRequest) async throws {
        let trimmedPrompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPrompt.isEmpty == false else {
            logger.debug(
                "Skipping inference: prompt is empty",
                metadata: ["conversationId": .string(request.conversationId.uuidString)]
            )
            return
        }

        var currentState = request.session
        guard currentState.provider != nil else {
            logger.error(
                "Missing provider on session",
                metadata: ["conversationId": .string(request.conversationId.uuidString)]
            )
            throw InferenceRunnerError.providerUnavailable
        }

        let inferenceId = idGenerator.next()
        let responseId = request.responseID ?? idGenerator.next()
        let requestId = request.requestID ?? responseId
        let replyToMessageID = request.replyToMessageID ?? requestId

        await inferenceStore.cancel(conversationId: request.conversationId)

        let inferenceItem = ConversationItemsCreateEvent.Item(
            text: trimmedPrompt,
            id: requestId
        )

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            items: [inferenceItem],
            prompt: trimmedPrompt,
            modelID: request.model,
            params: request.params
        )

        let maxAttempts = 3
        var attempt = 0
        var lastError: Error?

        while attempt < maxAttempts {
            attempt += 1

            guard currentState.provider != nil else {
                logger.error(
                    "Missing provider on session (attempt \(attempt))",
                    metadata: ["conversationId": .string(request.conversationId.uuidString)]
                )
                throw InferenceRunnerError.providerUnavailable
            }

            await inferenceStore.setActive(
                conversationId: request.conversationId,
                inferenceId: inferenceId,
                cancellation: InferenceCancellation(
                    sessionState: currentState,
                    conversationID: request.conversationId,
                    responseID: responseId
                )
            )

            do {
                logger.debug(
                    "Starting inference",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                        "model": .string(request.model),
                        "hasParams": .stringConvertible(request.params != nil),
                        "attempt": .stringConvertible(attempt)
                    ]
                )
                let result = try await inferenceSessions.runInference(
                    InferenceCommand(sessionState: currentState, request: inferenceRequest)
                )
                logger.debug(
                    "Inference completed",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                        "attempt": .stringConvertible(attempt)
                    ]
                )
                await handleResult(
                    result,
                    request: request,
                    responseId: responseId,
                    inferenceId: inferenceId
                )
                return
            } catch is CancellationError {
                await inferenceStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await applyConversationState(
                    request.conversationId,
                    state: .idle,
                    excluding: request.initiatingConnectionId
                )
                return
            } catch let error as InferenceSessionsError {
                lastError = error
                await inferenceStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                if let recovered = try await recoverState(
                    after: error,
                    attemptedState: currentState,
                    conversationId: request.conversationId
                ) {
                    logger.debug(
                        "Recovered session state after inference error",
                        metadata: [
                            "conversationId": .string(request.conversationId.uuidString),
                            "attempt": .stringConvertible(attempt)
                        ]
                    )
                    currentState = recovered
                    continue
                }
                await handleImmediateFailure(error: error, request: request)
                throw error
            } catch {
                lastError = error
                await inferenceStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await handleImmediateFailure(error: error, request: request)
                throw error
            }
        }

        if let lastError {
            throw lastError
        } else {
            throw InferenceSessionsError.sessionUnavailable(.llm)
        }
    }

    func cancel(conversationId: UUID) async {
        guard let context = await inferenceStore.takeContext(conversationId: conversationId) else {
            return
        }

        if let cancellation = context.cancellation {
            Task {
                do {
                    try await inferenceSessions.cancelInference(cancellation)
                } catch {
                    logger.debug(
                        "Failed to cancel inference",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                }
            }
        }

        await applyConversationState(
            conversationId,
            state: .idle,
            excluding: nil
        )
    }
}

private extension InferenceRunner {
    func recoverState(
        after error: InferenceSessionsError,
        attemptedState: SessionState,
        conversationId: UUID
    ) async throws -> SessionState? {
        guard error.isRecoverableForLease else { return nil }
        do {
            let recovered = try await inferenceSessions.withActiveSession(capability: .llm) { lease in
                lease.state
            }
            guard recovered != attemptedState else { return nil }
            return recovered
        } catch let recoveryError as InferenceSessionsError {
            logger.debug(
                "Failed to recover session state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: recoveryError))
                ]
            )
            return nil
        }
    }

    func handleResult(
        _ result: LlmResponseResult,
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async {
        switch result {
        case let .completed(message, completion):
            guard message.conversationID == request.conversationId,
                  completion.responseID == responseId else {
                logger.debug(
                    "Ignoring completion for mismatched response",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString)
                    ]
                )
                return
            }
            await handleMessageCreated(message, request: request)
            await finalizeCompletion(
                payload: completion,
                request: request,
                inferenceId: inferenceId
            )

        case let .failed(payload):
            guard payload.responseID == responseId else { return }
            await finalizeFailure(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )

        case let .cancelled(payload):
            guard payload.responseID == responseId else { return }
            await finalizeCancellation(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )
        }
    }

    func handleMessageCreated(
        _ message: ConversationItemAddedEvent,
        request: InferenceRequest
    ) async {
        guard message.conversationID == request.conversationId else { return }

        let snapshot = MessageSnapshot(
            id: message.messageID,
            conversationId: message.conversationID,
            seq: message.seq,
            isDeleted: message.isDeleted,
            role: message.role,
            text: message.text,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt
        )

        do {
            try await messageRepo.upsert(snapshot)
            try await conversationRepo.markActivity(
                conversationId: message.conversationID,
                at: message.updatedAt
            )
        } catch {
            logger.error(
                "Failed to persist assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }

        do {
            try await eventEmitter.sendMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: message.conversationID,
                initiating: request.initiatingConnectionId
            )
        } catch {
            logger.error(
                "Failed to emit assistant message",
                metadata: [
                    "conversationId": .string(message.conversationID.uuidString),
                    "messageId": .string(message.messageID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func finalizeCompletion(
        payload: ConversationResponseCompletedEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            excluding: request.initiatingConnectionId
        )
        logger.debug(
            "Inference completed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
    }

    func finalizeFailure(
        payload: ConversationResponseFailedEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .error(payload.error.message),
            excluding: request.initiatingConnectionId
        )
        await eventEmitter.sendError(
            msg: payload.error.message,
            ws: nil,
            connectionId: request.initiatingConnectionId,
            details: ["conversation_id": payload.conversationID.uuidString]
        )
        logger.error(
            "Inference failed",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString),
                "error": .string(payload.error.message)
            ]
        )
    }

    func finalizeCancellation(
        payload: ConversationResponseCancelledEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await inferenceStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .idle,
            excluding: request.initiatingConnectionId
        )
        logger.debug(
            "Inference cancelled",
            metadata: [
                "conversationId": .string(payload.conversationID.uuidString),
                "responseId": .string(payload.responseID.uuidString)
            ]
        )
    }

    func handleImmediateFailure(
        error: Error,
        request: InferenceRequest
    ) async {
        let message = error.localizedDescription
        await applyConversationState(
            request.conversationId,
            state: .error(message),
            excluding: request.initiatingConnectionId
        )
        await eventEmitter.sendError(
            msg: message,
            ws: nil,
            connectionId: request.initiatingConnectionId,
            details: ["conversation_id": request.conversationId.uuidString]
        )
        logger.error(
            "Failed to start inference",
            metadata: [
                "conversationId": .string(request.conversationId.uuidString),
                "error": .string(String(describing: error))
            ]
        )
    }

    func applyConversationState(
        _ conversationId: UUID,
        state: ConversationState,
        excluding _: UUID?
    ) async {
        do {
            try await conversationRepo.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(
                    ConversationDTO(snapshot: snapshot),
                    excluding: nil
                )
            }
        } catch {
            logger.error(
                "Failed to apply conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}

private extension InferenceSessionsError {
    var isRecoverableForLease: Bool {
        switch self {
        case .sessionUnavailable, .sessionNotConnected:
            return true
        default:
            return false
        }
    }
}
