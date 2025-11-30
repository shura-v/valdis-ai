import Foundation
import Logging

protocol InferenceRunning: Sendable {
    func run(_ request: InferenceRequest) async throws
}

struct InferenceRequest: Equatable, Sendable {
    var session: SessionState
    var conversationId: UUID
    var prompt: String
    var model: String
    var params: LLMParams?
    var requestID: UUID?
    var responseID: UUID?
    var replyToMessageID: UUID?
    var history: [MessageSnapshot]

    init(
        session: SessionState,
        conversationId: UUID,
        prompt: String,
        model: String,
        params: LLMParams?,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        replyToMessageID: UUID? = nil,
        history: [MessageSnapshot] = []
    ) {
        self.session = session
        self.conversationId = conversationId
        self.prompt = prompt
        self.model = model
        self.params = params
        self.requestID = requestID
        self.responseID = responseID
        self.replyToMessageID = replyToMessageID
        self.history = history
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
    private let promptOrchestrator: PromptOrchestrator?
    private let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let promptModeResolver: @Sendable (_ request: InferenceRequest) -> PromptMode

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        inferenceStore: InferenceContextStore,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider,
        idGenerator: IdGenerator,
        logger: Logger = Logger(label: "Inference.Runner"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        promptOrchestrator: PromptOrchestrator? = nil,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in nil },
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        promptModeResolver: @escaping @Sendable (_ request: InferenceRequest) -> PromptMode = { _ in .text }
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
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.promptModeResolver = promptModeResolver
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
        let promptMode = promptModeResolver(request)
        let promptEnvelope = await makePromptEnvelope(
            for: request,
            mode: promptMode
        )

        await inferenceStore.cancel(conversationId: request.conversationId)
        await inferenceStore.setActive(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )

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
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope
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
                inferenceId: inferenceId
            )

            do {
                var startMetadata: Logger.Metadata = [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                    "model": .string(request.model),
                    "attempt": .stringConvertible(attempt),
                    "hasParams": .stringConvertible(request.params != nil),
                    "promptMode": .string(promptMode.rawValue)
                ]
                if let params = request.params {
                    startMetadata.merge(loggerMetadata(for: params)) { current, _ in current }
                }
                if let promptEnvelope {
                    startMetadata["systemPromptCount"] = .stringConvertible(promptEnvelope.systemPrompts.count)
                    startMetadata["historyCount"] = .stringConvertible(promptEnvelope.history.count)
                    startMetadata["promptMessageCount"] = .stringConvertible(promptEnvelope.history.count)
                    if promptEnvelope.systemPrompts.isEmpty == false {
                        let systemSummary = promptEnvelope.systemPrompts.enumerated().map { index, chunk in
                            "[\(index)] \(chunk.content)"
                        }
                        startMetadata["systemPrompts"] = .string(systemSummary.joined(separator: " | "))
                    }
                    if let numKeep = promptEnvelope.numKeepTokens {
                        startMetadata["numKeepTokens"] = .stringConvertible(numKeep)
                    }
                } else {
                    let historyCount = request.history.count
                    startMetadata["historyCount"] = .stringConvertible(historyCount)
                    startMetadata["promptMessageCount"] = .stringConvertible(historyCount)
                }
                logger.debug(
                    "Starting inference",
                    metadata: startMetadata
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
}

private extension InferenceRunner {
    func makePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode
    ) async -> PromptEnvelope? {
        guard let promptOrchestrator,
              let config = promptConfigResolver(request.session.provider, request.params) else {
            return nil
        }
        let language = await languageResolver()
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: request.history,
            params: request.params,
            config: config
        )
    }

    func recoverState(
        after error: InferenceSessionsError,
        attemptedState: SessionState,
        conversationId: UUID
    ) async throws -> SessionState? {
        guard error.isRecoverableForLease else { return nil }
        do {
            let recovered = try await inferenceSessions.withActiveSession(capability: .llm) { state in
                state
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
                conversationId: message.conversationID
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
            state: .idle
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
            state: .error(payload.error.message)
        )
        await eventEmitter.sendError(
            msg: payload.error.message,
            ws: nil,
            conversationId: payload.conversationID,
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
            state: .idle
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
            state: .error(message)
        )
        await eventEmitter.sendError(
            msg: message,
            ws: nil,
            conversationId: request.conversationId,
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
        state: ConversationState
    ) async {
        do {
            try await conversationRepo.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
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

    private func loggerMetadata(for params: LLMParams) -> Logger.Metadata {
        var metadata: Logger.Metadata = [:]
        if let maxMessages = params.maxContextMessages {
            metadata["maxContextMessages"] = .stringConvertible(maxMessages)
        }
        if let contextTokens = params.contextWindowTokens {
            metadata["contextWindowTokens"] = .stringConvertible(contextTokens)
        }
        return metadata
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
