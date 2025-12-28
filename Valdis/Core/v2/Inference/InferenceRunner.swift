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

actor InferenceRunner: InferenceRunning {
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let runtimeStore: ConversationRuntimeStore
    private let eventEmitter: any RealtimeEventEmitting
    private let dateProvider: DateProvider
    private let idGenerator: IdGenerator
    private let logger: Logger
    private let capabilitySessions: CapabilitySessionsClient
    private let inferenceSessions: InferenceSessionsClient
    private let promptOrchestrator: PromptOrchestrator?
    private let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let titleGenerator: ConversationTitleGenerator?

    private enum PromptAssemblyMode {
        case stateful
        case stateless
    }

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        runtimeStore: ConversationRuntimeStore,
        eventEmitter: any RealtimeEventEmitting,
        dateProvider: DateProvider,
        idGenerator: IdGenerator,
        logger: Logger = Logger(label: "Inference.Runner"),
        capabilitySessions: CapabilitySessionsClient = .noop,
        inferenceSessions: InferenceSessionsClient = .noop,
        promptOrchestrator: PromptOrchestrator? = nil,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in nil },
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        titleGenerator: ConversationTitleGenerator? = nil
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.runtimeStore = runtimeStore
        self.eventEmitter = eventEmitter
        self.dateProvider = dateProvider
        self.idGenerator = idGenerator
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.inferenceSessions = inferenceSessions
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.titleGenerator = titleGenerator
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
        let promptMode = request.promptMode
        let promptAssemblyMode = promptAssemblyMode(for: currentState)
        let promptEnvelope = await makePromptEnvelope(
            for: request,
            mode: promptMode,
            assemblyMode: promptAssemblyMode
        )

        await runtimeStore.cancelInference(conversationId: request.conversationId)
        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            items: [],
            modelID: request.model,
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope,
            promptMode: promptMode
        )

        do {
            var startMetadata: Logger.Metadata = [
                "conversationId": .string(request.conversationId.uuidString),
                "responseId": .string(responseId.uuidString),
                "model": .string(request.model),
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
                    "responseId": .string(responseId.uuidString)
                ]
            )
            await handleResult(
                result,
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        } catch let error as InferenceSessionsError {
            await runtimeStore.clear(
                conversationId: request.conversationId,
                inferenceId: inferenceId
            )
            await handleImmediateFailure(error: error, request: request)
            throw error
        } catch {
            await runtimeStore.clear(
                conversationId: request.conversationId,
                inferenceId: inferenceId
            )
            await handleImmediateFailure(error: error, request: request)
            throw error
        }
    }
}

private extension InferenceRunner {
    private func makePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode,
        assemblyMode: PromptAssemblyMode
    ) async -> PromptEnvelope? {
        guard let promptOrchestrator,
              let config = promptConfigResolver(request.session.provider, request.params) else {
            return nil
        }
        let language = await languageResolver()
        let envelope = await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: request.history,
            params: request.params,
            config: config
        )
        switch assemblyMode {
        case .stateful:
            var slimmed = envelope
            if let latestUser = latestUserChunk(from: request.history) {
                slimmed.history = [latestUser]
            } else {
                slimmed.history = []
            }
            return slimmed
        case .stateless:
            return envelope
        }
    }

    private func promptAssemblyMode(for session: SessionState) -> PromptAssemblyMode {
        if session.provider?.kind == .apple {
            return .stateful
        }
        return .stateless
    }

    func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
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
                "responseId": .string(payload.responseID.uuidString)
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
            state: .error(.failed)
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
            state: .error(.failed)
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
