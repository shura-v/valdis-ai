import Foundation
import FoundationModels
import Logging

private typealias MetadataValue = Logger.MetadataValue

@available(iOS 26, macOS 26, *)
final actor AppleFoundationLlmCapability: StatefulToolLoopContinuingLlmCapability, SummarizingLlmCapability {
    private static let isLanguageValidationEnabled = false
    private struct LogMetadataContext: Sendable {
        let snapshot: ProviderSnapshot
        let conversationID: UUID?
        let responseID: UUID?

        init(
            snapshot: ProviderSnapshot,
            conversationID: UUID? = nil,
            responseID: UUID? = nil
        ) {
            self.snapshot = snapshot
            self.conversationID = conversationID
            self.responseID = responseID
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            if let conversationID {
                metadata["conversationId"] = .string(conversationID.uuidString)
            }
            if let responseID {
                metadata["responseId"] = .string(responseID.uuidString)
            }
            metadata["providerKind"] = .string(snapshot.kind.rawValue)
            metadata["connectionType"] = .string(snapshot.connectionType.rawValue)
            return metadata
        }
    }

    private let snapshot: ProviderSnapshot
    private let languageResolver: @Sendable () async -> String
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger
    private let runtimeStore: ConversationRuntimeStore
    private let attachmentBinaryResolver: AttachmentBinaryResolver
    private let attachmentPayloadEncoders: AttachmentPayloadEncoders
    private var modelSupportCache: [String: LlmModelSupportSnapshot] = [:]
    private var conversationSequences: [UUID: Int] = [:]

    init(
        snapshot: ProviderSnapshot,
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.AppleFoundationLlmCapability"),
        runtimeStore: ConversationRuntimeStore,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults
    ) {
        self.snapshot = snapshot
        self.languageResolver = languageResolver
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger
        self.runtimeStore = runtimeStore
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentPayloadEncoders = attachmentPayloadEncoders
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
        // Statefully streamed responses are cancelled by task cancellation upstream.
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        let events = try await createResponseEvents(request)
        let collector = LlmResponseResultCollector(
            dateProvider: dateProvider,
            errorPayloadProvider: { message in
                RealtimeErrorPayload(
                    message: message,
                    details: [
                        "providerKind": self.snapshot.kind.rawValue,
                        "connectionType": self.snapshot.connectionType.rawValue
                    ]
                )
            }
        )
        return await collector.collectResponse(from: events, request: request)
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        guard request.promptMode == .title else {
            throw ProviderError.operationFailed("Use ensureSession/sendTurn for Apple stateful provider")
        }

        try validateAvailability()
        let supportSnapshot = modelSupportCache[request.modelID] ?? .unknown
        let imageAttachmentCount = request.history.reduce(0) { partialResult, message in
            partialResult + message.attachmentIDs.count
        }

        guard let envelope = request.promptEnvelope,
              let latestUser = envelope.history.last(where: { $0.role == .user })
        else {
            throw ProviderError.operationFailed("Missing prompt envelope for stateless request")
        }

        let now = dateProvider()
        let context = LogMetadataContext(snapshot: snapshot)
        logger.debug(
            "(Inference) (title) model support cache",
            metadata: context.metadata([
                "model": .string(request.modelID),
                "modelSupportImage": .string(supportSnapshot.image.rawValue),
                "imageAttachmentCount": .stringConvertible(imageAttachmentCount)
            ])
        )

        guard let transcript = AppleTranscriptUtils().transcript(
            systemPrompts: envelope.systemPrompts,
            history: Array(envelope.history.dropLast()),
            dropLastHistoryEntry: false,
            tools: request.tools
        ) else {
            throw ProviderError.operationFailed("Failed to build transcript for stateless request")
        }

        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )

        return AsyncStream { continuation in
            let task = Task<Void, Never> {
                do {
                    logger.debug(
                        "(Inference) (title) streamResponse start",
                        metadata: [
                            "promptChars": .stringConvertible(latestUser.content.count),
                            "promptBytes": .stringConvertible(latestUser.content.utf8.count)
                        ]
                    )
                    let responseStream = session.streamResponse(
                        to: latestUser.content,
                        options: generationOptions(from: request.params)
                    )
                    var latestContent = ""
                    for try await snapshot in responseStream {
                        try Task.checkCancellation()
                        latestContent = snapshot.content
                    }

                    let text = latestContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    let toolCalls = try AppleTranscriptUtils().latestUnresolvedToolCalls(from: session.transcript)
                    if toolCalls.isEmpty == false {
                        let bridged = ProviderToolCallEventBridge.stream(
                            leadingText: text,
                            toolCalls: toolCalls,
                            uuidProvider: uuidProvider,
                            failurePayload: ProviderToolCallEventBridge.unavailableFailurePayload(
                                provider: "apple_foundation_models",
                                toolCalls: toolCalls,
                                fallbackDetails: [
                                    "providerKind": snapshot.kind.rawValue,
                                    "connectionType": snapshot.connectionType.rawValue
                                ]
                            )
                        )
                        for await event in bridged {
                            yield(continuation: continuation, request: request, event: event)
                        }
                        continuation.finish()
                        return
                    }

                    guard text.isEmpty == false else {
                        throw ProviderError.operationFailed("Response stream returned no content")
                    }
                    let seq = nextSequence(for: request.conversationID)
                    continuation.yield(
                        .completed(
                            message: ConversationItemAddedEvent(
                                conversationID: request.conversationID,
                                messageID: uuidProvider(),
                                seq: seq,
                                role: .assistant,
                                text: text,
                                attachmentIDs: [],
                                createdAt: now,
                                updatedAt: now,
                                isDeleted: false
                            ),
                            completion: ConversationResponseCompletedEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                updatedAt: now
                            )
                        )
                    )
                    continuation.finish()
                } catch {
                    if error is CancellationError {
                        continuation.yield(
                            .cancelled(
                                ConversationResponseCancelledEvent(
                                    conversationID: request.conversationID,
                                    responseID: request.responseID,
                                    updatedAt: now
                                )
                            )
                        )
                    } else {
                        let payload = makeAppleInferenceErrorPayload(
                            for: error,
                            fallbackDetails: [
                                "providerKind": snapshot.kind.rawValue,
                                "connectionType": snapshot.connectionType.rawValue
                            ]
                        )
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
                    }
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func ensureSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO]
    ) async throws {
        try validateAvailability()
        guard let transcript = makeTranscript(
            instructions: instructions,
            history: history,
            tools: tools
        ) else {
                throw ProviderError.operationFailed("Failed to build transcript for stateful session")
            }
        logger.debug(
            "(Inference) (stateful-init) ensureSession",
            metadata: [
                "instructionCount": .stringConvertible(instructions.count),
                "instructionChars": .stringConvertible(instructions.reduce(0) { $0 + $1.count }),
                "instructionBytes": .stringConvertible(instructions.reduce(0) { $0 + $1.utf8.count }),
                "transcript": .string("redacted")
            ]
        )
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(session),
            for: conversationID
        )
    }

    func statefulContext(conversationID: UUID, dropLastUser: Bool) async throws -> StatefulTranscriptContext {
        guard let session = await Self.getConversationSession(
            runtimeStore: runtimeStore,
            conversationID: conversationID
        ) else {
            throw ProviderError.operationFailed("Missing stateful session")
        }
        let extracted = extractContext(from: session, dropLastUser: dropLastUser)
        return extracted
    }

    func sendTurn(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams? = nil
    ) async throws -> LlmResponseResult {
        let events = try await sendTurnEvents(
            conversationID: conversationID,
            responseID: responseID,
            userText: userText,
            params: params
        )
        let collector = LlmResponseResultCollector(
            dateProvider: dateProvider,
            errorPayloadProvider: { message in
                RealtimeErrorPayload(
                    message: message,
                    details: [
                        "providerKind": self.snapshot.kind.rawValue,
                        "connectionType": self.snapshot.connectionType.rawValue
                    ]
                )
            }
        )
        return await collector.collectResponse(
            from: events,
            request: LlmInferenceRequest(
                conversationID: conversationID,
                responseID: responseID,
                requestID: responseID,
                replyToMessageID: nil,
                modelID: ProviderDefaults.LLM.Apple.defaultModelID,
                params: params
            )
        )
    }

    func sendTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams? = nil
    ) async throws -> AsyncStream<InferenceEvent> {
        try validateAvailability()
        let now = dateProvider()

        guard let session = await Self.getConversationSession(
            runtimeStore: runtimeStore,
            conversationID: conversationID
        ) else {
            throw ProviderError.operationFailed("Missing stateful session")
        }

        let promptText = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard promptText.isEmpty == false else {
            let error = RealtimeErrorPayload(
                message: "Empty prompt",
                details: [
                    "providerKind": snapshot.kind.rawValue,
                    "connectionType": snapshot.connectionType.rawValue
                ]
            )
            return AsyncStream { continuation in
                continuation.yield(.failed(
                    ConversationResponseFailedEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        error: error,
                        updatedAt: now
                    )
                ))
                continuation.finish()
            }
        }

        return makeStatefulTurnEventStream(
            session: session,
            conversationID: conversationID,
            responseID: responseID,
            promptText: promptText,
            params: params,
            allowEmptyPrompt: false,
            now: now
        )
    }

    func continueTurnEventsAfterToolResults(
        conversationID: UUID,
        responseID: UUID,
        params: LLMParams?,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        try validateAvailability()
        guard let latestRound = rounds.last else {
            throw ProviderError.operationFailed("Missing tool execution round")
        }

        guard let session = await Self.getConversationSession(
            runtimeStore: runtimeStore,
            conversationID: conversationID
        ) else {
            throw ProviderError.operationFailed("Missing stateful session")
        }

        var transcriptEntries = Array(session.transcript)
        for (toolCall, toolResult) in zip(latestRound.toolCalls, latestRound.toolResults) {
            transcriptEntries.append(
                try AppleTranscriptUtils().toolOutputEntry(
                    for: toolCall,
                    result: toolResult
                )
            )
        }

        let continuedSession = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: Transcript(entries: transcriptEntries)
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(continuedSession),
            for: conversationID
        )

        return makeStatefulTurnEventStream(
            session: continuedSession,
            conversationID: conversationID,
            responseID: responseID,
            promptText: "",
            params: params,
            allowEmptyPrompt: true,
            now: dateProvider()
        )
    }

    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        try validateAvailability()

        guard let prompt = promptEnvelope.history.last(where: { $0.role == .user }) else {
            throw ProviderError.operationFailed("Missing summary prompt")
        }

        guard let transcript = AppleTranscriptUtils().transcript(
            systemPrompts: promptEnvelope.systemPrompts,
            history: Array(promptEnvelope.history.dropLast()),
            dropLastHistoryEntry: false,
            tools: request.tools
        ) else {
            throw ProviderError.operationFailed("Failed to build transcript for summary request")
        }

        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        let context = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )

        do {
            logger.debug(
                "(Inference) (summarize) streamResponse start",
                metadata: context.metadata([
                    "promptChars": .stringConvertible(prompt.content.count),
                    "promptBytes": .stringConvertible(prompt.content.utf8.count)
                ])
            )
            let responseStream = session.streamResponse(
                to: prompt.content,
                options: generationOptions(from: request.params)
            )
            var latestContent = ""
            for try await snapshot in responseStream {
                try Task.checkCancellation()
                latestContent = snapshot.content
            }
            let trimmed = latestContent.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard trimmed.isEmpty == false else {
                throw ProviderError.operationFailed("Summary stream returned no content")
            }
            return trimmed
        } catch {
            if error is CancellationError {
                throw error
            }
            if isContextWindowExceeded(error) {
                throw LlmOverflowError.contextWindowExceeded
            }
            logger.error(
                "Summary generation failed",
                metadata: context.metadata([
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }
}

@available(iOS 26, macOS 26, *)
extension AppleFoundationLlmCapability {
    nonisolated func makeAppleInferenceErrorPayload(
        for error: Error,
        fallbackDetails: [String: String]
    ) -> RealtimeErrorPayload {
        appleInferenceErrorPayload(for: error, fallbackDetails: fallbackDetails)
    }
}

@available(iOS 26, macOS 26, *)
extension AppleFoundationLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()
        let context = LogMetadataContext(snapshot: snapshot)
        logger.debug(
            "Listing Foundation model inventory",
            metadata: context.metadata([
                "requestId": .string(request.requestID.uuidString)
            ])
        )

        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            if Self.isLanguageValidationEnabled {
                try await validateLanguageSupport(using: model, context: context)
            }
            let models = [
                LlmModel(
                    id: ProviderDefaults.LLM.Apple.defaultModelID,
                    displayName: ProviderDefaults.LLM.Apple.defaultModelDisplayName,
                    supportedInputs: .init(text: .supported, image: .unsupported)
                )
            ]
            modelSupportCache = makeUnknownModelSupportCache(models: models)
            return models
        case .unavailable(let reason):
            let description = String(describing: reason)
            logger.info(
                "Foundation model unavailable",
                metadata: context.metadata([
                    "reason": .string(description)
                ])
            )
            throw ProviderError.capabilityUnavailable(ProviderDefaults.LLM.Apple.unavailableErrorMessage)
        }
    }

    private func validateLanguageSupport(
        using model: SystemLanguageModel,
        context: LogMetadataContext
    ) async throws {
        let languageCode = await languageResolver()
        let normalized = Self.baseLanguageCode(languageCode)
        guard normalized.isEmpty == false else { return }

        let supportedLanguages = model.supportedLanguages
        guard supportedLanguages.isEmpty == false else { return }

        let supportedCodes = supportedLanguages.compactMap {
            $0.languageCode?.identifier.lowercased()
        }
        guard supportedCodes.contains(normalized) else {
            let supportedList = supportedLanguages
                .map(Self.languageIdentifier(for:))
                .sorted()
                .joined(separator: ", ")
            logger.error(
                "Foundation model language unsupported",
                metadata: context.metadata([
                    "appLanguage": .string(languageCode),
                    "normalizedLanguage": .string(normalized),
                    "supportedLanguages": .string(supportedList),
                    "locale": .string(Locale.current.identifier)
                ])
            )
            throw ProviderError.capabilityUnavailable(
                "Apple Foundation doesn't support \(languageCode) yet. Choose a supported language in Settings."
            )
        }
    }

    static func baseLanguageCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()
        if let splitIndex = lowercased.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lowercased[..<splitIndex])
        }
        return lowercased
    }

    static func languageIdentifier(for language: Locale.Language) -> String {
        let code = language.languageCode?.identifier
        let script = language.script?.identifier
        let region = language.region?.identifier

        var parts: [String] = []
        if let code {
            parts.append(code)
        }
        if let script {
            parts.append(script)
        }
        if let region {
            parts.append(region)
        }

        return parts.isEmpty ? String(describing: language) : parts.joined(separator: "-")
    }

    static func appleParams(from params: LLMParams?) -> LLMParams {
        var resolved = params ?? LLMParams()
        resolved.maxPromptTokens = ProviderDefaults.LLM.Apple.maxPromptTokens
        resolved.maxOutputTokens = ProviderDefaults.LLM.Apple.maxOutputTokens
        return resolved
    }

    nonisolated func generationOptions(from params: LLMParams?) -> GenerationOptions {
        var options = GenerationOptions()
        options.temperature = (params ?? LLMParams()).sanitizedTemperature()
        return options
    }
}

@available(iOS 26, macOS 26, *)
extension AppleFoundationLlmCapability {
    func makeStatefulTurnEventStream(
        session: LanguageModelSession,
        conversationID: UUID,
        responseID: UUID,
        promptText: String,
        params: LLMParams?,
        allowEmptyPrompt: Bool,
        now: Date
    ) -> AsyncStream<InferenceEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> {
                do {
                    logger.debug(
                        "(Inference) (stateful-turn) streamResponse start",
                        metadata: [
                            "promptChars": .stringConvertible(promptText.count),
                            "promptBytes": .stringConvertible(promptText.utf8.count),
                            "allowEmptyPrompt": .stringConvertible(allowEmptyPrompt)
                        ]
                    )
                    let responseStream = session.streamResponse(
                        to: promptText,
                        options: generationOptions(from: params)
                    )
                    var latestContent = ""
                    for try await snapshot in responseStream {
                        try Task.checkCancellation()
                        latestContent = snapshot.content
                    }

                    let text = latestContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    let toolCalls = try AppleTranscriptUtils().latestUnresolvedToolCalls(from: session.transcript)
                    if toolCalls.isEmpty == false {
                        let bridged = ProviderToolCallEventBridge.stream(
                            leadingText: text,
                            toolCalls: toolCalls,
                            uuidProvider: uuidProvider,
                            failurePayload: ProviderToolCallEventBridge.unavailableFailurePayload(
                                provider: "apple_foundation_models",
                                toolCalls: toolCalls,
                                fallbackDetails: [
                                    "providerKind": snapshot.kind.rawValue,
                                    "connectionType": snapshot.connectionType.rawValue
                                ]
                            )
                        )
                        for await event in bridged {
                            yield(
                                continuation: continuation,
                                request: LlmInferenceRequest(
                                    conversationID: conversationID,
                                    responseID: responseID,
                                    requestID: responseID,
                                    replyToMessageID: nil,
                                    modelID: ProviderDefaults.LLM.Apple.defaultModelID,
                                    params: params
                                ),
                                event: event
                            )
                        }
                        continuation.finish()
                        return
                    }

                    guard text.isEmpty == false else {
                        throw ProviderError.operationFailed("Response stream returned no content")
                    }
                    let seq = nextSequence(for: conversationID)
                    continuation.yield(
                        .completed(
                            message: ConversationItemAddedEvent(
                                conversationID: conversationID,
                                messageID: uuidProvider(),
                                seq: seq,
                                role: .assistant,
                                text: text,
                                attachmentIDs: [],
                                createdAt: now,
                                updatedAt: now,
                                isDeleted: false
                            ),
                            completion: ConversationResponseCompletedEvent(
                                conversationID: conversationID,
                                responseID: responseID,
                                updatedAt: now
                            )
                        )
                    )
                    continuation.finish()
                } catch {
                    if error is CancellationError {
                        continuation.yield(
                            .cancelled(
                                ConversationResponseCancelledEvent(
                                    conversationID: conversationID,
                                    responseID: responseID,
                                    updatedAt: now
                                )
                            )
                        )
                    } else {
                        let payload = makeAppleInferenceErrorPayload(
                            for: error,
                            fallbackDetails: [
                                "providerKind": snapshot.kind.rawValue,
                                "connectionType": snapshot.connectionType.rawValue
                            ]
                        )
                        continuation.yield(
                            .failed(
                                ConversationResponseFailedEvent(
                                    conversationID: conversationID,
                                    responseID: responseID,
                                    error: payload,
                                    updatedAt: now
                                )
                            )
                        )
                    }
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func getConversationSession(
        runtimeStore: ConversationRuntimeStore,
        conversationID: UUID
    ) async -> LanguageModelSession? {
        if let cached = await runtimeStore.conversationSession(for: conversationID) as? AppleStatefulSessionBox {
            return cached.session
        }
        return nil
    }

}

@available(iOS 26, macOS 26, *)
extension AppleFoundationLlmCapability {
    func extractContext(
        from session: LanguageModelSession,
        dropLastUser: Bool
    ) -> StatefulTranscriptContext {
        let parsed = AppleTranscriptUtils().extract(
            transcript: session.transcript,
            dropLastUser: dropLastUser
        )
        return StatefulTranscriptContext(
            instructions: parsed.instructions.isEmpty ? nil : parsed.instructions,
            history: parsed.history
        )
    }

    nonisolated func isContextWindowExceeded(_ error: Error) -> Bool {
        if let generationError = error as? LanguageModelSession.GenerationError,
           case .exceededContextWindowSize = generationError {
            return true
        }
        let description = String(describing: error).lowercased()
        return description.contains("context")
            && (description.contains("length") || description.contains("window"))
            && description.contains("exceed")
    }

    nonisolated func generationErrorMessage(for error: Error) -> String? {
        guard let generationError = error as? LanguageModelSession.GenerationError else {
            return nil
        }

        func preferredText(
            _ context: LanguageModelSession.GenerationError.Context
        ) -> String? {
            let trimmed = context.debugDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        func commonFallbacks() -> String? {
            if let failureReason = generationError.failureReason, failureReason.isEmpty == false {
                return failureReason
            }
            if let errorDescription = generationError.errorDescription, errorDescription.isEmpty == false {
                return errorDescription
            }
            if let recoverySuggestion = generationError.recoverySuggestion, recoverySuggestion.isEmpty == false {
                return recoverySuggestion
            }
            return nil
        }

        switch generationError {
        case .exceededContextWindowSize:
            return nil
        case .assetsUnavailable(let context),
             .unsupportedGuide(let context),
             .unsupportedLanguageOrLocale(let context),
             .decodingFailure(let context),
             .rateLimited(let context),
             .concurrentRequests(let context):
            return preferredText(context) ?? commonFallbacks()
        case .guardrailViolation(let context):
            return preferredText(context) ?? commonFallbacks()
        case .refusal(_, let context):
            return preferredText(context) ?? commonFallbacks()
        @unknown default:
            return commonFallbacks()
        }
    }

    nonisolated func generationError(from error: Error) -> GenerationError? {
        guard let appleError = error as? LanguageModelSession.GenerationError else {
            return nil
        }
        switch appleError {
        case .unsupportedLanguageOrLocale:
            return .unsupportedLanguage
        case .guardrailViolation:
            return .guardrailViolation
        case .rateLimited:
            return .rateLimited
        case .concurrentRequests:
            return .concurrentRequests
        case .assetsUnavailable:
            return .assetsUnavailable
        case .decodingFailure:
            return .decodingFailure
        case .refusal:
            return .refusal
        case .unsupportedGuide:
            return .unsupportedGuide
        case .exceededContextWindowSize:
            return nil
        @unknown default:
            return .unknown
        }
    }

    nonisolated func appleInferenceErrorPayload(
        for error: Error,
        fallbackDetails: [String: String]
    ) -> RealtimeErrorPayload {
        if isContextWindowExceeded(error) {
            let appError = AppError.from(LlmOverflowError.contextWindowExceeded)
            return RealtimeErrorPayload(
                message: appError.userFacingMessage,
                details: fallbackDetails.merging(
                    [
                        "error_type": ConversationErrorType(from: LlmOverflowError.contextWindowExceeded).rawValue,
                        "app_error_code": appError.code.stableCode
                    ],
                    uniquingKeysWith: { _, new in new }
                )
            )
        }

        if let generationError = generationError(from: error) {
            let appError = AppError.from(generationError)
            return RealtimeErrorPayload(
                message: generationErrorMessage(for: error) ?? appError.userFacingMessage,
                details: fallbackDetails.merging(
                    [
                        "error_type": ConversationErrorType(from: generationError).rawValue,
                        "app_error_code": appError.code.stableCode
                    ],
                    uniquingKeysWith: { _, new in new }
                )
            )
        }

        return LlmCapabilityAppErrorMapper.realtimePayload(
            for: error,
            fallbackDetails: fallbackDetails
        )
    }

    func validateAvailability() throws {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return
        case .unavailable(let reason):
            logger.info(
                "Foundation model unavailable",
                metadata: [
                    "reason": .string(String(describing: reason))
                ]
            )
            throw ProviderError.capabilityUnavailable(ProviderDefaults.LLM.Apple.unavailableErrorMessage)
        }
    }

    func makeTranscript(
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO]
    ) -> Transcript? {
        let systemPrompts = instructions.map { PromptChunk(role: .system, content: $0) }
        return AppleTranscriptUtils().transcript(
            systemPrompts: systemPrompts,
            history: history,
            dropLastHistoryEntry: false,
            tools: tools
        )
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }

    internal func yield(
        continuation: AsyncStream<InferenceEvent>.Continuation,
        request: LlmInferenceRequest,
        event: LlmResponseEventStreamBuilder.ProviderStepResult
    ) {
        let now = dateProvider()
        switch event {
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
            continuation.yield(
                .completed(
                    message: ConversationItemAddedEvent(
                        conversationID: request.conversationID,
                        messageID: uuidProvider(),
                        seq: nextSequence(for: request.conversationID),
                        role: .assistant,
                        text: payload.text,
                        attachmentIDs: payload.attachmentIDs,
                        createdAt: now,
                        updatedAt: now,
                        isDeleted: false
                    ),
                    completion: ConversationResponseCompletedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: now
                    )
                )
            )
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
}
