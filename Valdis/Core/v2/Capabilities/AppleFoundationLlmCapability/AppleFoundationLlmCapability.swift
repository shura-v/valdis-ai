import Foundation
import FoundationModels
import Logging

private typealias MetadataValue = Logger.MetadataValue

final actor AppleFoundationLlmCapability: StatefulLlmCapability {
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
    private let languageResolver: @Sendable () async -> String
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger: Logger
    private let runtimeStore: ConversationRuntimeStore

    init(
        snapshot: ProviderSnapshot,
        languageResolver: @escaping @Sendable () async -> String = { "en" },
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        logger: Logger = Logger(label: "Capabilities.AppleFoundationLlmCapability"),
        runtimeStore: ConversationRuntimeStore
    ) {
        self.snapshot = snapshot
        self.languageResolver = languageResolver
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.logger = logger
        self.runtimeStore = runtimeStore
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        try await performListModels(request)
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
        // Statefully streamed responses are cancelled by task cancellation upstream.
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        throw ProviderError.operationFailed("Use ensureSession/sendTurn for Apple stateful provider")
    }

    func ensureSession(conversationID: UUID, instructions: String) async throws {
        try validateAvailability()
        let session = LanguageModelSession(model: SystemLanguageModel.default) {
            instructions
        }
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
        let extracted = extractContext(from: session)
        var history = extracted.history
        if dropLastUser {
            if let lastUserIndex = history.lastIndex(where: { $0.role == .user }) {
                history.remove(at: lastUserIndex)
            }
        }
        return StatefulTranscriptContext(
            instructions: extracted.instructions,
            history: history
        )
    }

    func sendTurn(conversationID: UUID, responseID: UUID, userText: String) async throws -> LlmResponseResult {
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
            let responseStream = session.streamResponse(
                to: promptText,
                options: GenerationOptions()
            )
            var buffer = ""
            for try await snapshot in responseStream {
                try Task.checkCancellation()
                buffer.append(snapshot.content)
            }

            let text = buffer
            guard text.isEmpty == false else {
                throw ProviderError.operationFailed("Response stream returned no content")
            }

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
            let failed = ConversationResponseFailedEvent(
                conversationID: conversationID,
                responseID: responseID,
                error: RealtimeErrorPayload(
                    message: error.localizedDescription,
                    details: [
                        "providerKind": snapshot.kind.rawValue,
                        "connectionType": snapshot.connectionType.rawValue
                    ]
                ),
                updatedAt: now
            )
            return .failed(failed)
        }
    }
}

extension AppleFoundationLlmCapability {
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

private extension AppleFoundationLlmCapability {
    func extractContext(from session: LanguageModelSession) -> StatefulTranscriptContext {
        var instructionsText: String?
        var history: [PromptChunk] = []

        for entry in session.transcript {
            let roleLabel = entryRoleLabel(entry)
            guard let content = entryContent(entry) else { continue }
            switch roleLabel {
            case "instructions":
                if instructionsText == nil {
                    instructionsText = content
                }
            case "user":
                history.append(PromptChunk(role: .user, content: content))
            case "assistant":
                history.append(PromptChunk(role: .assistant, content: content))
            default:
                continue
            }
        }

        return StatefulTranscriptContext(
            instructions: instructionsText,
            history: history
        )
    }

    func entryRoleLabel(_ entry: Any) -> String? {
        let description = String(describing: entry).lowercased()
        if description.contains("(instructions)") {
            return "instructions"
        }
        if description.contains("(user)") {
            return "user"
        }
        if description.contains("(assistant)") {
            return "assistant"
        }
        if description.contains("assistant") {
            return "assistant"
        }
        if description.contains("user") {
            return "user"
        }
        return nil
    }

    func entryContent(_ entry: Any) -> String? {
        let mirror = Mirror(reflecting: entry)
        guard let payload = mirror.children.first?.value else { return nil }
        let payloadMirror = Mirror(reflecting: payload)
        guard let segments = payloadMirror.children.first(where: { $0.label == "segments" }) else {
            return nil
        }
        let segmentsMirror = Mirror(reflecting: segments.value)
        var texts: [String] = []
        for segment in segmentsMirror.children {
            let segmentMirror = Mirror(reflecting: segment.value)
            if let textChild = segmentMirror.children.first(where: { $0.label == "text" }) {
                texts.append(String(describing: textChild.value))
            }
        }
        let joined = texts.joined()
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func isContextWindowExceeded(_ error: Error) -> Bool {
        let description = String(describing: error).lowercased()
        return description.contains("context")
            && (description.contains("length") || description.contains("window"))
            && description.contains("exceed")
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
            throw ProviderError.capabilityUnavailable(Self.appleIntelligenceUnavailableMessage)
        }
    }
}
