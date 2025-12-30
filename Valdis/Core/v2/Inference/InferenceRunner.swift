import Foundation
import Logging

protocol InferenceRunning: Sendable {
    func run(_ request: InferenceRequest) async throws
}

struct InferenceRequest: Equatable, Sendable {
    var session: SessionState
    var conversationId: UUID
    var model: String
    var params: LLMParams?
    var requestID: UUID?
    var responseID: UUID?
    var replyToMessageID: UUID?
    var history: [MessageSnapshot]
    var promptMode: PromptMode

    init(
        session: SessionState,
        conversationId: UUID,
        model: String,
        params: LLMParams?,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        replyToMessageID: UUID? = nil,
        history: [MessageSnapshot] = [],
        promptMode: PromptMode = .text
    ) {
        self.session = session
        self.conversationId = conversationId
        self.model = model
        self.params = params
        self.requestID = requestID
        self.responseID = responseID
        self.replyToMessageID = replyToMessageID
        self.history = history
        self.promptMode = promptMode
    }
}

enum InferenceRunnerError: Error, Equatable, Sendable {
    case providerUnavailable
}

struct StatefulPrompt: Sendable {
    /// Instructions to use when creating/resetting a session. Nil means reuse existing session.
    var instructions: [String]?
    /// Current user text to send.
    var userText: String
    /// Generated summary checkpoint applied to the session.
    var summary: String? = nil
}

protocol StatefulPromptAssembling: Sendable {
    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt?
}

actor InferenceRunner: InferenceRunning {
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let runtimeStore: ConversationRuntimeStore
    let eventEmitter: any RealtimeEventEmitting
    let idGenerator: IdGenerator
    let dateProvider: DateProvider
    let logger: Logger
    let inferenceSessions: InferenceSessionsClient
    let promptOrchestrator: PromptOrchestrator
    let promptConfigResolver:
        @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    let languageResolver: @Sendable () async -> String
    let titleGenerator: ConversationTitleGenerator?
    let statefulPromptAssembler: any StatefulPromptAssembling
    let overflowSummarizer: AppleSummarizer?

    enum PromptAssemblyMode {
        case stateful
        case stateless
    }

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        runtimeStore: ConversationRuntimeStore,
        eventEmitter: any RealtimeEventEmitting,
        idGenerator: IdGenerator,
        dateProvider: DateProvider = .live,
        logger: Logger = Logger(label: "Inference.Runner"),
        inferenceSessions: InferenceSessionsClient = .noop,
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver:
            @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = {
                _,
                _ in nil
            },
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        titleGenerator: ConversationTitleGenerator? = nil,
        statefulPromptAssembler: any StatefulPromptAssembling = StatefulPromptAssemblerPassthrough(),
        overflowSummarizer: AppleSummarizer? = nil
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.runtimeStore = runtimeStore
        self.eventEmitter = eventEmitter
        self.idGenerator = idGenerator
        self.dateProvider = dateProvider
        self.logger = logger
        self.inferenceSessions = inferenceSessions
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.titleGenerator = titleGenerator
        self.statefulPromptAssembler = statefulPromptAssembler
        self.overflowSummarizer = overflowSummarizer
    }

    func run(_ request: InferenceRequest) async throws {
        let currentState = request.session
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
        let promptAssemblyMode = promptAssemblyMode(for: currentState)
        await runtimeStore.cancelInference(conversationId: request.conversationId)
        await runtimeStore.setActive(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )

        let inferenceTask = Task<Void, Never> {
            do {
                let result = try await runMode(
                    mode: promptAssemblyMode,
                    request: request,
                    requestId: requestId,
                    replyToMessageID: replyToMessageID,
                    responseId: responseId,
                    inferenceId: inferenceId,
                    currentState: currentState
                )

                logger.debug(
                    "Inference completed",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
                    ]
                )
                await handleResult(
                    result,
                    request: request,
                    responseId: responseId,
                    inferenceId: inferenceId
                )
            } catch let overflow as LlmOverflowError {
                await handleOverflow(
                    overflow,
                    request: request,
                    responseId: responseId,
                    inferenceId: inferenceId
                )
            } catch is CancellationError {
                guard await runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                ) else {
                    return
                }
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await applyConversationState(
                    request.conversationId,
                    state: .idle
                )
            } catch let error as InferenceSessionsError {
                guard await runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                ) else {
                    return
                }
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await handleImmediateFailure(error: error, request: request)
            } catch {
                guard await runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                ) else {
                    return
                }
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await handleImmediateFailure(error: error, request: request)
            }
        }
        let attached = await runtimeStore.attachTask(
            conversationId: request.conversationId,
            inferenceId: inferenceId,
            task: inferenceTask
        )
        if attached == false {
            inferenceTask.cancel()
            return
        }
        await inferenceTask.value
    }
}

extension InferenceRunner {
    /// Assumes system prompts are static during a session; updates apply only on reset/overflow.
    func makeBasePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(request.session.provider, request.params) else {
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

    func promptAssemblyMode(for session: SessionState) -> PromptAssemblyMode {
        if session.provider?.kind == .apple {
            return .stateful
        }
        return .stateless
    }

    func handleResult(
        _ result: LlmResponseResult,
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async {
        switch result {
        case .completed(let message, let completion):
            guard message.conversationID == request.conversationId,
                completion.responseID == responseId
            else {
                logger.debug(
                    "Ignoring completion for mismatched response",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(responseId.uuidString),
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

        case .failed(let payload):
            guard payload.responseID == responseId else { return }
            await finalizeFailure(
                payload: payload,
                request: request,
                inferenceId: inferenceId
            )

        case .cancelled(let payload):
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
            kind: message.kind,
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
                    "error": .string(String(describing: error)),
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
                    "error": .string(String(describing: error)),
                ]
            )
        }

    }

    func persistSummaryCheckpoint(
        conversationId: UUID,
        text: String
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }

        let timestamp = dateProvider.now()
        let snapshot = MessageSnapshot(
            id: idGenerator.next(),
            conversationId: conversationId,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            kind: .summaryCheckpoint,
            origin: .text,
            text: trimmed,
            createdAt: timestamp,
            updatedAt: timestamp
        )

        do {
            try await messageRepo.upsert(snapshot)
            try await conversationRepo.markActivity(
                conversationId: conversationId,
                at: timestamp
            )
        } catch {
            logger.error(
                "Failed to persist summary checkpoint",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageId": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return
        }

        do {
            try await eventEmitter.sendMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: conversationId
            )
        } catch {
            logger.error(
                "Failed to emit summary checkpoint",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageId": .string(snapshot.id.uuidString),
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
        await runtimeStore.clear(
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
                "responseId": .string(payload.responseID.uuidString),
            ]
        )

        if let titleGenerator {
            await titleGenerator.requestGeneration(
                conversationId: payload.conversationID,
                request: request
            )
        }
    }

    func finalizeFailure(
        payload: ConversationResponseFailedEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await runtimeStore.clear(
            conversationId: payload.conversationID,
            inferenceId: inferenceId
        )
        await applyConversationState(
            payload.conversationID,
            state: .error(ConversationErrorType(details: payload.error.details))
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
                "error": .string(payload.error.message),
            ]
        )
    }

    func finalizeCancellation(
        payload: ConversationResponseCancelledEvent,
        request: InferenceRequest,
        inferenceId: UUID
    ) async {
        await runtimeStore.clear(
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
                "responseId": .string(payload.responseID.uuidString),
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
            state: .error(ConversationErrorType(from: error))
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
                "error": .string(String(describing: error)),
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
                    "error": .string(String(describing: error)),
                ]
            )
        }
    }

    func loggerMetadata(for params: LLMParams) -> Logger.Metadata {
        var metadata: Logger.Metadata = [:]
        if let contextTokens = params.contextWindowTokens {
            metadata["contextWindowTokens"] = .stringConvertible(contextTokens)
        }
        return metadata
    }
}

extension InferenceSessionsError {
    var isRecoverableForLease: Bool {
        switch self {
        case .sessionUnavailable, .sessionNotConnected:
            return true
        default:
            return false
        }
    }
}

struct StatefulPromptAssemblerPassthrough: StatefulPromptAssembling {
    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        nil
    }
}

extension InferenceRunner {
    func runMode(
        mode: PromptAssemblyMode,
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
        ) async throws -> LlmResponseResult {
        switch mode {
        case .stateless:
            return try await runStateless(
                request: request,
                requestId: requestId,
                replyToMessageID: replyToMessageID,
                responseId: responseId,
                inferenceId: inferenceId,
                currentState: currentState
            )
        case .stateful:
            return try await runStateful(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        }
    }

}
