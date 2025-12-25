import Foundation
import FoundationModels
import Logging

private typealias MetadataValue = Logger.MetadataValue

final actor AppleFoundationLlmCapability: LlmCapability {
    private static let isLanguageValidationEnabled = false
    private static let appleIntelligenceUnavailableMessage =
        "Go to System Settings and enable Apple Intelligence."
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
    private let promptOrchestrator: PromptOrchestrator
    private let promptConfig: PromptOrchestratorConfig
    private let languageResolver: @Sendable () async -> String
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger

    private var responseTasks: [UUID: Task<LlmResponseResult, Never>] = [:]
    private var pendingCancellations: Set<UUID> = []
    private var conversationSequences: [UUID: Int] = [:]

    init(
        snapshot: ProviderSnapshot,
        promptOrchestrator: PromptOrchestrator,
        promptConfig: PromptOrchestratorConfig = PromptOrchestratorConfig(contextWindowTokens: 0),
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.AppleFoundationLlmCapability")
    ) {
        self.snapshot = snapshot
        self.promptOrchestrator = promptOrchestrator
        self.promptConfig = promptConfig
        self.languageResolver = languageResolver
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await performCreateResponse(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }
}

private extension AppleFoundationLlmCapability {
    func performListModels(_ request: LlmModelListRequest) async throws -> [String] {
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
            return [ProviderDefaults.LLM.Apple.defaultModelID]
        case .unavailable(let reason):
            let description = String(describing: reason)
            logger.info(
                "Foundation model unavailable",
                metadata: context.metadata([
                    "reason": .string(description)
                ])
            )
            throw ProviderError.capabilityUnavailable(Self.appleIntelligenceUnavailableMessage)
        }
    }

    func performCreateResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try Task.checkCancellation()
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )

        if pendingCancellations.remove(request.responseID) != nil {
            logger.info(
                "Completion cancelled before start",
                metadata: requestContext.metadata()
            )
            return .cancelled(
                makeCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID
                )
            )
        }

        if responseTasks[request.responseID] != nil {
            logger.warning(
                "Duplicate createResponse invocation",
                metadata: requestContext.metadata()
            )
            throw ProviderError.operationFailed("Response already in flight for \(request.responseID)")
        }

        let snapshot = snapshot
        let promptOrchestrator = promptOrchestrator
        let promptConfig = promptConfig
        let languageResolver = languageResolver
        let dateProvider = dateProvider
        let uuidProvider = uuidProvider
        let logger = logger
        let nextSequence: @Sendable (UUID) async -> Int = { [self] conversationID in
            await self.nextSequence(for: conversationID)
        }

        let task = Task<LlmResponseResult, Never> {
            do {
                try Task.checkCancellation()
                let events = await streamResponseEvents(
                    request: request,
                    snapshot: snapshot,
                    promptOrchestrator: promptOrchestrator,
                    promptConfig: promptConfig,
                    languageResolver: languageResolver,
                    dateProvider: dateProvider,
                    uuidProvider: uuidProvider,
                    nextSequence: nextSequence,
                    logger: logger,
                    context: requestContext
                )
                return await collectResponse(
                    from: events,
                    request: request,
                    dateProvider: dateProvider,
                    snapshot: snapshot
                )
            } catch is CancellationError {
                return .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: dateProvider()
                    )
                )
            } catch {
                let failure = ConversationResponseFailedEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    error: RealtimeErrorPayload(
                        message: error.localizedDescription,
                        details: [
                            "providerKind": snapshot.kind.rawValue,
                            "connectionType": snapshot.connectionType.rawValue
                        ]
                    ),
                    updatedAt: dateProvider()
                )
                return .failed(failure)
            }
        }

        responseTasks[request.responseID] = task
        let result = await task.value
        responseTasks.removeValue(forKey: request.responseID)

        switch result {
        case let .completed(message, completion):
            logger.info(
                "Completion finished",
                metadata: requestContext.metadata([
                    "messageId": MetadataValue.string(message.messageID.uuidString)
                ])
            )
            _ = completion
        case .cancelled:
            logger.info(
                "Completion cancelled",
                metadata: requestContext.metadata()
            )
        case let .failed(payload):
            logger.error(
                "Completion failed",
                metadata: requestContext.metadata([
                    "error": .string(payload.error.message)
                ])
            )
        }

        return result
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
        resolved.contextWindowTokens = ProviderDefaults.LLM.Apple.defaultContextWindowTokens
        return resolved
    }
}

private extension AppleFoundationLlmCapability {
    private func streamResponseEvents(
        request: LlmInferenceRequest,
        snapshot: ProviderSnapshot,
        promptOrchestrator: PromptOrchestrator,
        promptConfig: PromptOrchestratorConfig,
        languageResolver: @escaping @Sendable () async -> String,
        dateProvider: @escaping @Sendable () -> Date,
        uuidProvider: @escaping @Sendable () -> UUID,
        nextSequence: @escaping @Sendable (UUID) async -> Int,
        logger: Logger,
        context: LogMetadataContext
    ) async -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> { () async -> Void in
                do {
                    try Task.checkCancellation()
                    let language = await languageResolver()
                    let contextTokens = ProviderDefaults.LLM.Apple.defaultContextWindowTokens
                    let effectiveParams = Self.appleParams(from: request.params)
                    let effectiveConfig = PromptOrchestratorConfig(
                        contextWindowTokens: contextTokens,
                        tokenizer: promptConfig.tokenizer
                    )
                    var preparationMetadata: Logger.Metadata = [
                        "requestId": .string(request.requestID.uuidString),
                        "promptMode": .string(request.promptMode.rawValue)
                    ]
                    preparationMetadata["contextTokens"] = .stringConvertible(contextTokens)
                    logger.debug(
                        "Preparing prompt",
                        metadata: context.metadata(preparationMetadata)
                    )
                    let envelope = await promptOrchestrator.makeEnvelope(
                        mode: request.promptMode,
                        language: language,
                        history: request.history,
                        params: effectiveParams,
                        config: effectiveConfig
                    )
                    let promptText = makePromptText(envelope: envelope)
                    guard promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                        throw ProviderError.operationFailed("Empty prompt")
                    }
                    let promptTokenCount = await promptConfig.tokenizer.count(promptText)
                    var startMetadata: Logger.Metadata = [
                        "model": MetadataValue.string(request.modelID),
                        "historyCount": MetadataValue.stringConvertible(request.history.count),
                        "promptMessageCount": MetadataValue.stringConvertible(envelope.history.count),
                        "promptMode": MetadataValue.string(request.promptMode.rawValue)
                    ]
                    startMetadata["contextTokens"] = MetadataValue.stringConvertible(contextTokens)
                    startMetadata["hasParams"] = MetadataValue.stringConvertible(true)
                    if let custom = effectiveParams.userCustomPrompt, custom.isEmpty == false {
                        startMetadata["hasCustomPrompt"] = MetadataValue.stringConvertible(true)
                    }
                    if let promptTokenCount {
                        startMetadata["promptTokenCount"] = MetadataValue.stringConvertible(promptTokenCount)
                    } else {
                        startMetadata["promptTokenCount"] = MetadataValue.string("unavailable")
                    }
                    startMetadata["requestId"] = MetadataValue.string(request.requestID.uuidString)
                    logger.info(
                        "Starting completion",
                        metadata: context.metadata(startMetadata)
                    )

                    let session = LanguageModelSession(model: SystemLanguageModel.default) {
                        makeInstructionsText(envelope: envelope)
                    }

                    let responseStream = session.streamResponse(
                        to: promptText,
                        options: GenerationOptions()
                    )
                    var latestText: String?
                    for try await snapshot in responseStream {
                        try Task.checkCancellation()
                        latestText = snapshot.content
                    }

                    guard let text = latestText else {
                        throw ProviderError.operationFailed("Response stream returned no content")
                    }

                    let now = dateProvider()
                    let messageID = uuidProvider()
                    let seq = await nextSequence(request.conversationID)
                    let message = ConversationItemAddedEvent(
                        conversationID: request.conversationID,
                        messageID: messageID,
                        seq: seq,
                        role: .assistant,
                        text: text,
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
                    logger.error(
                        "Foundation completion failed",
                        metadata: context.metadata([
                            "error": .string(String(describing: error))
                        ])
                    )
                    let failure = ConversationResponseFailedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        error: RealtimeErrorPayload(
                            message: error.localizedDescription,
                            details: [
                                "providerKind": snapshot.kind.rawValue,
                                "connectionType": snapshot.connectionType.rawValue
                            ]
                        ),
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

    func collectResponse(
        from events: AsyncStream<LlmSessionEvent>,
        request: LlmInferenceRequest,
        dateProvider: @Sendable () -> Date,
        snapshot: ProviderSnapshot
    ) async -> LlmResponseResult {
        var message: ConversationItemAddedEvent?

        for await event in events {
            if Task.isCancelled {
                return .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: dateProvider()
                    )
                )
            }

            switch event {
            case let .conversationItemAdded(payload):
                message = payload

            case let .conversationItemUpdated(payload):
                message = ConversationItemAddedEvent(
                    conversation_id: payload.conversation_id,
                    message: payload.message
                )

            case let .responseCompleted(payload):
                guard let message else {
                    let failure = ConversationResponseFailedEvent(
                        conversationID: payload.conversationID,
                        responseID: payload.responseID,
                        error: RealtimeErrorPayload(
                            message: "Assistant response missing",
                            details: [
                                "providerKind": snapshot.kind.rawValue,
                                "connectionType": snapshot.connectionType.rawValue
                            ]
                        ),
                        updatedAt: dateProvider()
                    )
                    return .failed(failure)
                }
                return .completed(message: message, completion: payload)

            case let .responseFailed(payload):
                return .failed(payload)

            case let .responseCancelled(payload):
                return .cancelled(payload)

            case .connected,
                 .disconnected,
                 .error,
                 .conversationCreated,
                 .conversationUpdated,
                 .conversationDeleted,
                 .conversationListResponse,
                 .providerTagsResponse,
                 .responseCreated,
                 .unknown:
                break
            }
        }

        let failure = ConversationResponseFailedEvent(
            conversationID: request.conversationID,
            responseID: request.responseID,
            error: RealtimeErrorPayload(
                message: "Response stream ended without completion",
                details: [
                    "providerKind": snapshot.kind.rawValue,
                    "connectionType": snapshot.connectionType.rawValue
                ]
            ),
            updatedAt: dateProvider()
        )
        return .failed(failure)
    }

    func makePromptText(envelope: PromptEnvelope) -> String {
        var lines: [String] = []
        lines.reserveCapacity(envelope.history.count + 1)

        for chunk in envelope.history {
            lines.append("\(roleLabel(for: chunk.role)): \(chunk.content)")
        }

        if envelope.history.last?.role == .user {
            lines.append("Assistant:")
        }

        return lines.joined(separator: "\n\n")
    }

    func makeInstructionsText(envelope: PromptEnvelope) -> String {
        envelope.systemPrompts.map(\.content).joined(separator: "\n\n")
    }

    func roleLabel(for role: PromptChunk.Role) -> String {
        switch role {
        case .system:
            return "System"
        case .user:
            return "User"
        case .assistant:
            return "Assistant"
        }
    }
}

private extension AppleFoundationLlmCapability {
    func cancel(taskFor responseID: UUID) async {
        if let task = responseTasks[responseID] {
            task.cancel()
        } else {
            pendingCancellations.insert(responseID)
        }
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }

    func makeCancelledEvent(
        conversationID: UUID,
        responseID: UUID
    ) -> ConversationResponseCancelledEvent {
        ConversationResponseCancelledEvent(
            conversationID: conversationID,
            responseID: responseID,
            updatedAt: dateProvider()
        )
    }
}
