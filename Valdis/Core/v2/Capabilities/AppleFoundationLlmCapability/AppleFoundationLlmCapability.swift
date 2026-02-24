import Foundation
import FoundationModels
import Logging

private typealias MetadataValue = Logger.MetadataValue

@available(iOS 26, macOS 26, *)
final actor AppleFoundationLlmCapability: StatefulLlmCapability, SummarizingLlmCapability {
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
            dropLastHistoryEntry: false
        ) else {
            throw ProviderError.operationFailed("Failed to build transcript for stateless request")
        }

        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )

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
            guard text.isEmpty == false else {
                throw ProviderError.operationFailed("Response stream returned no content")
            }
            logger.debug(
                "(Inference) (title) streamResponse completed",
                metadata: [
                    "promptChars": .stringConvertible(latestUser.content.count),
                    "promptBytes": .stringConvertible(latestUser.content.utf8.count),
                    "responseChars": .stringConvertible(text.count),
                    "responseBytes": .stringConvertible(text.utf8.count)
                ]
            )

            let added = ConversationItemAddedEvent(
                conversation_id: request.conversationID,
                message: MessageDTO(
                    id: uuidProvider(),
                    conversation_id: request.conversationID,
                    seq: 0,
                    role: .assistant,
                    text: text,
                    created_at: now,
                    updated_at: now
                )
            )
            let completed = ConversationResponseCompletedEvent(
                conversation_id: request.conversationID,
                response_id: request.responseID,
                updated_at: now
            )
            return .completed(message: added, completion: completed)
        } catch {
            if error is CancellationError {
                throw error
            }
            if isContextWindowExceeded(error) {
                throw LlmOverflowError.contextWindowExceeded
            }
            var details: [String: String] = [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue
            ]
            if let gen = generationError(from: error) {
                let mapped = ConversationErrorType(from: gen)
                details["error_type"] = mapped.rawValue
            }
            let message = generationErrorMessage(for: error) ?? error.localizedDescription
            logger.error(
                "Title generation failed",
                metadata: context.metadata([
                    "conversationId": .string(request.conversationID.uuidString),
                    "responseId": .string(request.responseID.uuidString),
                    "error": .string(String(describing: error))
                ])
            )
            let failed = ConversationResponseFailedEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                error: RealtimeErrorPayload(
                    message: message,
                    details: details
                ),
                updatedAt: now
            )
            return .failed(failed)
        }
    }

    func ensureSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk]
    ) async throws {
        try validateAvailability()
        guard let transcript = makeTranscript(
            instructions: instructions,
            history: history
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
            let failed = ConversationResponseFailedEvent(
                conversationID: conversationID,
                responseID: responseID,
                error: error,
                updatedAt: now
            )
            return .failed(failed)
        }

        do {
            logger.debug(
                "(Inference) (stateful-turn) streamResponse start",
                metadata: [
                    "promptChars": .stringConvertible(promptText.count),
                    "promptBytes": .stringConvertible(promptText.utf8.count)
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

            let text = latestContent
            guard text.isEmpty == false else {
                throw ProviderError.operationFailed("Response stream returned no content")
            }
            logger.debug(
                "(Inference) (stateful-turn) streamResponse completed",
                metadata: [
                    "promptChars": .stringConvertible(promptText.count),
                    "promptBytes": .stringConvertible(promptText.utf8.count),
                    "responseChars": .stringConvertible(text.count),
                    "responseBytes": .stringConvertible(text.utf8.count)
                ]
            )

            let added = ConversationItemAddedEvent(
                conversation_id: conversationID,
                message: MessageDTO(
                    id: uuidProvider(),
                    conversation_id: conversationID,
                    seq: 0,
                    role: .assistant,
                    text: text,
                    created_at: now,
                    updated_at: now
                )
            )
            let completed = ConversationResponseCompletedEvent(
                conversation_id: conversationID,
                response_id: responseID,
                updated_at: now
            )
            return .completed(message: added, completion: completed)
        } catch {
            if error is CancellationError {
                throw error
            }
            if isContextWindowExceeded(error) {
                throw LlmOverflowError.contextWindowExceeded
            }
            var details: [String: String] = [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue
            ]
            if let gen = generationError(from: error) {
                let mapped = ConversationErrorType(from: gen)
                details["error_type"] = mapped.rawValue
            }
            let message = generationErrorMessage(for: error) ?? error.localizedDescription
            let failed = ConversationResponseFailedEvent(
                conversationID: conversationID,
                responseID: responseID,
                error: RealtimeErrorPayload(
                    message: message,
                    details: details
                ),
                updatedAt: now
            )
            return .failed(failed)
        }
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
            dropLastHistoryEntry: false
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
private extension AppleFoundationLlmCapability {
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
private extension AppleFoundationLlmCapability {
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
        history: [PromptChunk]
    ) -> Transcript? {
        let instructionEntries: [[String: Any]] = instructions.map { text in
            [
                "role": "instructions",
                "id": UUID().uuidString,
                "contents": [
                    [
                        "id": UUID().uuidString,
                        "type": "text",
                        "text": text
                    ]
                ]
            ]
        }
        let historyEntries = AppleTranscriptUtils().makeHistoryEntries(
            from: history,
            dropLast: false
        )
        let json: [String: Any] = [
            "version": 1,
            "type": "FoundationModels.Transcript",
            "transcript": [
                "entries": instructionEntries + historyEntries
            ]
        ]
        guard JSONSerialization.isValidJSONObject(json) else {
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(Transcript.self, from: data)
        } catch {
            return nil
        }
    }
}
