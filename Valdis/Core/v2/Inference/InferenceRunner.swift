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
    private let promptOrchestrator: PromptOrchestrator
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
        promptOrchestrator: PromptOrchestrator,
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
        await runtimeStore.cancelInference(conversationId: request.conversationId)
        await runtimeStore.setActive(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )
        let promptEnvelope = await assemblePrompt(
            for: request,
            mode: promptMode,
            assemblyMode: promptAssemblyMode,
            inferenceId: inferenceId
        )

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

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            logger.debug(
                "Skipping stale inference start",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString)
                ]
            )
            return
        }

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

        let inferenceTask = Task<Void, Never> {
            do {
                guard await runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                ) else {
                    logger.debug(
                        "Skipping inference start: no longer active",
                        metadata: [
                            "conversationId": .string(request.conversationId.uuidString),
                            "responseId": .string(responseId.uuidString)
                        ]
                    )
                    return
                }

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
            } catch is CancellationError {
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await applyConversationState(
                    request.conversationId,
                    state: .idle
                )
            } catch let error as InferenceSessionsError {
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await handleImmediateFailure(error: error, request: request)
            } catch {
                await runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: inferenceId
                )
                await handleImmediateFailure(error: error, request: request)
            }
        }
        await runtimeStore.attachTask(
            conversationId: request.conversationId,
            inferenceId: inferenceId,
            task: inferenceTask
        )
        await inferenceTask.value
    }
}

private extension InferenceRunner {
    /// Assumes system prompts are static during a session; updates apply only on reset/overflow.
    private func makeBasePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode,
        assemblyMode: PromptAssemblyMode
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(request.session.provider, request.params) else {
            return nil
        }
        let language = await languageResolver()
        let history: [MessageSnapshot]
        switch assemblyMode {
        case .stateful:
            history = []
        case .stateless:
            history = request.history
        }
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: history,
            params: request.params,
            config: config
        )
    }

    private func promptAssemblyMode(for session: SessionState) -> PromptAssemblyMode {
        if session.provider?.kind == .apple {
            return .stateful
        }
        return .stateless
    }

    private func assemblePrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        assemblyMode: PromptAssemblyMode,
        inferenceId: UUID
    ) async -> PromptEnvelope? {
        switch assemblyMode {
        case .stateless:
            let base = await makeBasePromptEnvelope(
                for: request,
                mode: mode,
                assemblyMode: assemblyMode
            )
            return base
        case .stateful:
            if let summary = await runtimeStore.summary(for: request.conversationId),
               await runtimeStore.existingConversationSession(for: request.conversationId) != nil {
                guard let latestUser = latestUserChunk(from: request.history) else {
                    logger.error(
                        "Missing latest user message for stateful reuse",
                        metadata: [
                            "conversationId": .string(request.conversationId.uuidString),
                            "responseId": .string(request.responseID?.uuidString ?? "")
                        ]
                    )
                    return nil
                }
                let envelope = makeStatefulEnvelope(
                    systemPrompts: summary.systemPrompts,
                    summary: summary,
                    latestUser: latestUser,
                    mode: mode
                )
                return envelope
            }

            let base = await makeBasePromptEnvelope(
                for: request,
                mode: mode,
                assemblyMode: assemblyMode
            )
            let summary = await resolveInitialSummary(
                for: request,
                baseEnvelope: base,
                inferenceId: inferenceId
            )
            let systemPrompts = summary?.systemPrompts ?? base?.systemPrompts ?? []
            guard let latestUser = latestUserChunk(from: request.history) else {
                logger.error(
                    "Missing latest user message for stateful init",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(request.responseID?.uuidString ?? "")
                    ]
                )
                return nil
            }
            let envelope = makeStatefulEnvelope(
                systemPrompts: systemPrompts,
                summary: summary,
                latestUser: latestUser,
                mode: mode
            )
            return envelope
        }
    }

    private func resolveInitialSummary(
        for request: InferenceRequest,
        baseEnvelope: PromptEnvelope?,
        inferenceId: UUID
    ) async -> ConversationRuntimeStore.SummaryCheckpoint? {
        guard let baseEnvelope else { return nil }
        let historyForSummary = Array(request.history.dropLast())
        if historyForSummary.isEmpty {
            let checkpoint = ConversationRuntimeStore.SummaryCheckpoint(
                summaryText: "",
                createdAt: dateProvider.now(),
                systemPrompts: baseEnvelope.systemPrompts
            )
            await runtimeStore.setSummary(
                checkpoint,
                for: request.conversationId
            )
            return checkpoint
        }

        let instructions = makeInstructionsText(
            systemPrompts: baseEnvelope.systemPrompts,
            summaryText: nil
        )
        guard let session = await getOrCreateSummarizerSession(
            instructions: instructions,
            conversationId: request.conversationId
        ) else {
            return nil
        }

        let prompt = makeSummaryPrompt(history: historyForSummary)
        let summaryText: String?
        do {
            summaryText = try await streamTextResponse(
                from: session,
                prompt: prompt
            )
        } catch {
            logger.error(
                "Failed to generate summary",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            summaryText = nil
        }

        let checkpoint = ConversationRuntimeStore.SummaryCheckpoint(
            summaryText: summaryText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            createdAt: dateProvider.now(),
            systemPrompts: baseEnvelope.systemPrompts
        )
        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        await runtimeStore.setSummary(
            checkpoint,
            for: request.conversationId
        )
        return checkpoint
    }

    private func latestUserChunk(from history: [PromptChunk]) -> PromptChunk? {
        history.last(where: { $0.role == .user })
    }

    private func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
    }

    private func makeInstructionsText(
        systemPrompts: [PromptChunk],
        summaryText: String?
    ) -> String {
        var prompts = systemPrompts
        if let summaryText, summaryText.isEmpty == false {
            prompts.append(PromptChunk(role: .system, content: summaryText))
        }
        return prompts.map(\.content).joined(separator: "\n\n")
    }

    private func makeSummaryPrompt(history: [MessageSnapshot]) -> String {
        var lines: [String] = history.map { snapshot in
            let role = snapshot.role == .user ? "User" : "Assistant"
            return "\(role): \(snapshot.text)"
        }
        lines.append("Summarize the conversation above concisely for future turns.")
        return lines.joined(separator: "\n\n")
    }

    private func makeStatefulEnvelope(
        systemPrompts: [PromptChunk],
        summary: ConversationRuntimeStore.SummaryCheckpoint?,
        latestUser: PromptChunk?,
        mode: PromptMode
    ) -> PromptEnvelope {
        var prompts = systemPrompts
        if let summaryText = summary?.summaryText, summaryText.isEmpty == false {
            prompts.append(PromptChunk(role: .system, content: summaryText))
        }
        var history: [PromptChunk] = []
        if let latestUser {
            history = [latestUser]
        }
        return PromptEnvelope(
            mode: mode,
            language: .appPreferred,
            systemPrompts: prompts,
            history: history,
            numKeepTokens: nil
        )
    }

    private func getOrCreateSummarizerSession(
        instructions: String,
        conversationId: UUID
    ) async -> LanguageModelSession? {
        if let cached = await runtimeStore.summarizerSession(
            for: conversationId,
            instructions: instructions
        ) {
            return cached
        }

        let session = LanguageModelSession(model: SystemLanguageModel.default) {
            instructions
        }
        await runtimeStore.setSummarizerSession(
            session,
            instructions: instructions,
            for: conversationId
        )
        return session
    }

    private func streamTextResponse(
        from session: LanguageModelSession,
        prompt: String
    ) async throws -> String {
        let responseStream = session.streamResponse(
            to: prompt,
            options: GenerationOptions()
        )
        var latestText: String?
        for try await snapshot in responseStream {
            try Task.checkCancellation()
            latestText = snapshot.content
        }
        guard let latestText else {
            throw ProviderError.operationFailed("Response stream returned no content")
        }
        return latestText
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
