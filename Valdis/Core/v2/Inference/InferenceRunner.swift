import Foundation
import Logging

protocol InferenceRunning: Sendable {
    func run(_ request: InferenceRequest) async throws
    func runEvents(_ request: InferenceRequest) async throws -> AsyncStream<InferenceEvent>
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
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?
    var globalSystemPrompt: String?
    var tools: [ToolDefinitionDTO]
    var realtimeClientID: UUID?
    var clientTools: [ToolDefinitionDTO]

    init(
        session: SessionState,
        conversationId: UUID,
        model: String,
        params: LLMParams?,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        replyToMessageID: UUID? = nil,
        history: [MessageSnapshot] = [],
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil,
        globalSystemPrompt: String? = nil,
        tools: [ToolDefinitionDTO] = [],
        realtimeClientID: UUID? = nil,
        clientTools: [ToolDefinitionDTO] = []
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
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
        self.globalSystemPrompt = globalSystemPrompt
        self.tools = tools
        self.realtimeClientID = realtimeClientID
        self.clientTools = clientTools
    }
}

enum InferenceRunnerError: Error, Equatable, Sendable {
    case providerUnavailable
    case streamEndedEarly
}

struct StatefulPrompt: Sendable {
    /// Instructions to use when creating/resetting a session. Nil means reuse existing session.
    var instructions: [String]?
    /// Current user text to send.
    var userText: String
    /// Generated summary checkpoint applied to the session.
    var summary: String? = nil
    /// Transcript history used when creating a new stateful session (not reused).
    var transcriptHistory: [PromptChunk] = []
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
    let defaultSummarizer: (any LlmSummarizer)?
    let responseLifecycleHandler: any InferenceResponseLifecycleHandling
    let toolExecutor: ToolExecutorClient
    let clientToolExecutionBroker: ClientToolExecutionBroker?

    enum PromptAssemblyMode {
        case stateful
        case stateless
    }

    struct ExecutionContext: Sendable {
        var currentState: SessionState
        var inferenceId: UUID
        var responseId: UUID
        var requestId: UUID
        var replyToMessageID: UUID
        var promptAssemblyMode: PromptAssemblyMode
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
        defaultSummarizer: (any LlmSummarizer)? = nil,
        responseLifecycleHandler: (any InferenceResponseLifecycleHandling)? = nil,
        toolExecutor: ToolExecutorClient = .noop,
        clientToolExecutionBroker: ClientToolExecutionBroker? = nil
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
        self.defaultSummarizer = defaultSummarizer
        self.toolExecutor = toolExecutor
        self.clientToolExecutionBroker = clientToolExecutionBroker
        self.responseLifecycleHandler = responseLifecycleHandler ?? InferenceResponseLifecycleHandler(
            conversationRepo: conversationRepo,
            messageRepo: messageRepo,
            eventEmitter: eventEmitter,
            logger: logger,
            titleGenerator: titleGenerator
        )
    }

    func run(_ request: InferenceRequest) async throws {
        let context = try await prepareExecutionContext(for: request)
        let events = await startEventStream(for: request, context: context)
        await responseLifecycleHandler.consume(
            events: events,
            request: request,
            responseId: context.responseId
        )
    }
}

extension InferenceRunner {
    enum OverflowRetryHandlingResult {
        case deliveredTerminal
        case endedEarlyWithoutOutput
        case endedEarlyAfterOutput
        case abandoned
    }

    func replayOverflowRetryEvents(
        _ events: AsyncStream<InferenceEvent>,
        request: InferenceRequest,
        context: ExecutionContext,
        continuation: AsyncStream<InferenceEvent>.Continuation
    ) async -> OverflowRetryHandlingResult {
        var emittedNonTerminal = false

        for await event in events {
            guard await self.runtimeStore.matches(
                conversationId: request.conversationId,
                inferenceId: context.inferenceId
            ) else {
                return .abandoned
            }

            if event.isTerminal {
                await self.runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                )
                continuation.yield(event)
                return .deliveredTerminal
            }

            emittedNonTerminal = true
            continuation.yield(event)
        }

        return emittedNonTerminal ? .endedEarlyAfterOutput : .endedEarlyWithoutOutput
    }

    func runEvents(_ request: InferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        let context = try await prepareExecutionContext(for: request)
        return await startEventStream(for: request, context: context)
    }

    func prepareExecutionContext(for request: InferenceRequest) async throws -> ExecutionContext {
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

        return ExecutionContext(
            currentState: currentState,
            inferenceId: inferenceId,
            responseId: responseId,
            requestId: requestId,
            replyToMessageID: replyToMessageID,
            promptAssemblyMode: promptAssemblyMode
        )
    }

    func startEventStream(
        for request: InferenceRequest,
        context: ExecutionContext
    ) async -> AsyncStream<InferenceEvent> {
        let pair = AsyncStream<InferenceEvent>.makeStream(bufferingPolicy: .unbounded)
        let inferenceTask = Task<Void, Never> {
            defer { pair.continuation.finish() }

            do {
                let events = try await self.runMode(
                    mode: context.promptAssemblyMode,
                    request: request,
                    requestId: context.requestId,
                    replyToMessageID: context.replyToMessageID,
                    responseId: context.responseId,
                    inferenceId: context.inferenceId,
                    currentState: context.currentState
                )
                var didFinishTerminal = false
                for await event in events {
                    guard await self.runtimeStore.matches(
                        conversationId: request.conversationId,
                        inferenceId: context.inferenceId
                    ) else {
                        return
                    }

                    if request.session.provider?.kind == .apple,
                       case let .failed(failed) = event,
                       failed.error.details["app_error_code"] == AppError.from(LlmOverflowError.contextWindowExceeded).code.stableCode {
                        if let overflowEvents = await self.handleAppleOverflowEvents(
                            request: request,
                            responseId: context.responseId,
                            inferenceId: context.inferenceId
                        ) {
                            switch await self.replayOverflowRetryEvents(
                                overflowEvents,
                                request: request,
                                context: context,
                                continuation: pair.continuation
                            ) {
                            case .deliveredTerminal, .abandoned:
                                return
                            case .endedEarlyAfterOutput:
                                await self.runtimeStore.clear(
                                    conversationId: request.conversationId,
                                    inferenceId: context.inferenceId
                                )
                                pair.continuation.yield(
                                    .failed(
                                        failurePayload(
                                            conversationId: request.conversationId,
                                            responseId: context.responseId,
                                            error: InferenceRunnerError.streamEndedEarly
                                        )
                                    )
                                )
                                return
                            case .endedEarlyWithoutOutput:
                                break
                            }
                        }
                    }

                    if event.isTerminal && didFinishTerminal == false {
                        didFinishTerminal = true
                        await self.runtimeStore.clear(
                            conversationId: request.conversationId,
                            inferenceId: context.inferenceId
                        )
                        self.logger.debug(
                            "Inference run finished",
                            metadata: [
                                "conversationId": .string(request.conversationId.uuidString),
                                "responseId": .string(context.responseId.uuidString),
                            ]
                        )
                    }

                    pair.continuation.yield(event)
                }

                guard didFinishTerminal == false,
                      await self.runtimeStore.matches(
                          conversationId: request.conversationId,
                          inferenceId: context.inferenceId
                      )
                else {
                    return
                }

                await self.runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                )
                self.logger.error(
                    "Inference event stream ended without terminal event",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(context.responseId.uuidString)
                    ]
                )
                pair.continuation.yield(
                    .failed(
                        failurePayload(
                            conversationId: request.conversationId,
                            responseId: context.responseId,
                            error: InferenceRunnerError.streamEndedEarly
                        )
                    )
                )
            } catch let overflow as LlmOverflowError {
                guard await self.runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                ) else {
                    return
                }

                if request.session.provider?.kind == .apple,
                   let overflowEvents = await self.handleAppleOverflowEvents(
                       request: request,
                       responseId: context.responseId,
                       inferenceId: context.inferenceId
                   ) {
                    switch await self.replayOverflowRetryEvents(
                        overflowEvents,
                        request: request,
                        context: context,
                        continuation: pair.continuation
                    ) {
                    case .deliveredTerminal, .abandoned:
                        return
                    case .endedEarlyAfterOutput:
                        await self.runtimeStore.clear(
                            conversationId: request.conversationId,
                            inferenceId: context.inferenceId
                        )
                        pair.continuation.yield(
                            .failed(
                                failurePayload(
                                    conversationId: request.conversationId,
                                    responseId: context.responseId,
                                    error: InferenceRunnerError.streamEndedEarly
                                )
                            )
                        )
                        return
                    case .endedEarlyWithoutOutput:
                        break
                    }
                }

                _ = overflow
                await self.runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                )
                self.logger.error(
                    "Inference overflow",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(context.responseId.uuidString)
                    ]
                )
                pair.continuation.yield(
                    .failed(
                        failurePayload(
                            conversationId: request.conversationId,
                            responseId: context.responseId,
                            error: LlmOverflowError.contextWindowExceeded
                        )
                    )
                )
            } catch is CancellationError {
                guard await self.runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                ) else {
                    return
                }

                await self.runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                )
                pair.continuation.yield(
                    .cancelled(
                        cancelledPayload(
                            conversationId: request.conversationId,
                            responseId: context.responseId
                        )
                    )
                )
            } catch {
                guard await self.runtimeStore.matches(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                ) else {
                    return
                }

                await self.runtimeStore.clear(
                    conversationId: request.conversationId,
                    inferenceId: context.inferenceId
                )
                pair.continuation.yield(
                    .failed(
                        failurePayload(
                            conversationId: request.conversationId,
                            responseId: context.responseId,
                            error: error
                        )
                    )
                )
            }
        }

        let attached = await runtimeStore.attachTask(
            conversationId: request.conversationId,
            inferenceId: context.inferenceId,
            task: inferenceTask
        )
        if attached == false {
            inferenceTask.cancel()
            pair.continuation.finish()
        }

        pair.continuation.onTermination = { _ in
            inferenceTask.cancel()
        }

        return pair.stream
    }

    func failurePayload(
        conversationId: UUID,
        responseId: UUID,
        error: Error
    ) -> ConversationResponseFailedEvent {
        let appError = inferenceAppError(from: error)
        return ConversationResponseFailedEvent(
            conversationID: conversationId,
            responseID: responseId,
            error: RealtimeErrorPayload(
                message: appError.userFacingMessage,
                details: inferenceErrorDetails(from: error, appError: appError)
            ),
            updatedAt: dateProvider.now()
        )
    }

    func cancelledPayload(
        conversationId: UUID,
        responseId: UUID
    ) -> ConversationResponseCancelledEvent {
        ConversationResponseCancelledEvent(
            conversationID: conversationId,
            responseID: responseId,
            updatedAt: dateProvider.now()
        )
    }

    func inferenceAppError(from error: Error) -> AppError {
        if let runnerError = error as? InferenceRunnerError {
            switch runnerError {
            case .providerUnavailable:
                break
            case .streamEndedEarly:
                return AppError(code: .inference(.streamEndedEarly))
            }
        }

        if let appError = LlmCapabilityAppErrorMapper.appError(from: error) {
            return appError
        }

        if case let .capabilityUnavailable(reason) = error as? ProviderError {
            return AppError(
                code: .provider(.misconfigured),
                context: nil,
                details: AppErrorDetails([
                    "provider_error": "capability_unavailable",
                    "provider_reason": reason
                ]),
                underlying: AppErrorUnderlying(
                    domain: String(reflecting: ProviderError.self),
                    code: 0,
                    description: reason
                )
            )
        }

        return AppError.from(error)
    }

    func inferenceErrorDetails(
        from error: Error,
        appError: AppError
    ) -> [String: String] {
        var details: [String: String] = [
            "error_type": ConversationErrorType(from: error).rawValue,
            "app_error_code": appError.code.stableCode
        ]

        if let context = appError.context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        if let underlying = appError.underlying {
            details["underlying_domain"] = underlying.domain
            details["underlying_code"] = String(underlying.code)
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                details["underlying_description"] = description
            }
        }

        return details
    }

    /// Assumes system prompts are static during a session; updates apply only on reset/overflow.
    func makeBasePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(request.session.provider, request.params) else {
            return nil
        }
        let language = await resolvedPromptLanguage(for: request)
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: request.history,
            params: request.params,
            globalSystemPrompt: request.globalSystemPrompt,
            config: config,
            provider: request.session.provider
        )
    }

    func resolvedPromptLanguage(for request: InferenceRequest) async -> String {
        if let languageCode = request.languageCode?.nonEmpty {
            return languageCode
        }
        return await languageResolver()
    }

    func promptAssemblyMode(for session: SessionState) -> PromptAssemblyMode {
        if session.provider?.kind == .apple {
            return .stateful
        }
        return .stateless
    }

    func loggerMetadata(for params: LLMParams) -> Logger.Metadata {
        var metadata: Logger.Metadata = [:]
        metadata["temperature"] = .stringConvertible(params.sanitizedTemperature())
        if let promptTokens = params.maxPromptTokens {
            metadata["maxPromptTokens"] = .stringConvertible(promptTokens)
        }
        if let maxTokens = params.maxOutputTokens {
            metadata["maxOutputTokens"] = .stringConvertible(maxTokens)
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

extension InferenceRunner {
    func runMode(
        mode: PromptAssemblyMode,
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
        ) async throws -> AsyncStream<InferenceEvent> {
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
                requestId: requestId,
                replyToMessageID: replyToMessageID,
                responseId: responseId,
                inferenceId: inferenceId,
                currentState: currentState
            )
        }
    }

}
