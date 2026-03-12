import Foundation

struct LlmModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct LlmModel: Equatable, Sendable {
    var supportedInputs: LlmModelSupportedInputs
    var id: String
    var displayName: String?

    init(
        id: String,
        displayName: String? = nil,
        supportedInputs: LlmModelSupportedInputs = .unknown
    ) {
        self.id = id
        self.displayName = displayName
        self.supportedInputs = supportedInputs
    }
}

struct LlmModelSupportedInputs: Equatable, Sendable {
    var text: LlmModalitySupportState
    var image: LlmModalitySupportState
    var tools: LlmModalitySupportState

    init(
        text: LlmModalitySupportState = .supported,
        image: LlmModalitySupportState = .unknown,
        tools: LlmModalitySupportState = .unknown
    ) {
        self.text = text
        self.image = image
        self.tools = tools
    }
}

extension LlmModelSupportedInputs {
    static let unknown = Self(text: .supported, image: .unknown, tools: .unknown)
}

struct LlmInferenceRequest: Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var requestID: UUID
    var replyToMessageID: UUID?
    var modelID: String
    var params: LLMParams?
    var history: [MessageSnapshot]
    var promptMode: PromptMode
    var promptEnvelope: PromptEnvelope?
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?
    var globalSystemPrompt: String?
    var tools: [ToolDefinitionDTO]

    init(
        conversationID: UUID,
        responseID: UUID,
        requestID: UUID,
        replyToMessageID: UUID?,
        modelID: String,
        params: LLMParams? = nil,
        history: [MessageSnapshot] = [],
        promptEnvelope: PromptEnvelope? = nil,
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil,
        globalSystemPrompt: String? = nil,
        tools: [ToolDefinitionDTO] = []
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.requestID = requestID
        self.replyToMessageID = replyToMessageID
        self.modelID = modelID
        self.params = params
        self.history = history
        self.promptEnvelope = promptEnvelope
        self.promptMode = promptMode
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
        self.globalSystemPrompt = globalSystemPrompt
        self.tools = tools
    }
}

struct LlmResponseResumeRequest: Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var requestID: UUID
    var replyToMessageID: UUID?
    var modelID: String
    var params: LLMParams?
    var promptMode: PromptMode
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?
    var globalSystemPrompt: String?

    init(
        conversationID: UUID,
        responseID: UUID,
        requestID: UUID,
        replyToMessageID: UUID?,
        modelID: String,
        params: LLMParams?,
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil,
        globalSystemPrompt: String? = nil
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.requestID = requestID
        self.replyToMessageID = replyToMessageID
        self.modelID = modelID
        self.params = params
        self.promptMode = promptMode
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
        self.globalSystemPrompt = globalSystemPrompt
    }
}

struct LlmResponseCancellation: Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID

    init(conversationID: UUID, responseID: UUID) {
        self.conversationID = conversationID
        self.responseID = responseID
    }
}

enum LlmResponseResult: Equatable, Sendable {
    case completed(
        message: ConversationItemAddedEvent,
        completion: ConversationResponseCompletedEvent
    )
    case failed(ConversationResponseFailedEvent)
    case cancelled(ConversationResponseCancelledEvent)
}

/// Errors specific to LLM execution that the runner may want to branch on.
enum LlmOverflowError: Error, Equatable, Sendable {
    case contextWindowExceeded
}

struct StatefulTranscriptContext: Equatable, Sendable {
    var instructions: [String]?
    var history: [PromptChunk]
}

protocol LlmCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }
    var conversationsFacet: LlmConversationsFacet? { get }
    var transportConnection: (any TransportConnection)? { get }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel]
    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult
    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent>
    func resumeResponse(_ request: LlmResponseResumeRequest) async throws -> LlmResponseResult
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws
    func modelListError(for requestID: UUID) async -> String?
    func unloadModel(_ modelID: String) async throws
}

protocol LlmSummarizer: Sendable {
    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String
}

/// Optional capability support for running a summary without emitting conversation events.
protocol SummarizingLlmCapability: LlmCapability, LlmSummarizer {}

protocol StatefulLlmCapability: LlmCapability {
    /// Create or reset a stateful session with given instructions.
    func ensureSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO]
    ) async throws
    /// Send a single user turn to the active stateful session.
    func sendTurn(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> LlmResponseResult
    func sendTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> AsyncStream<InferenceEvent>
    /// Returns current instructions and transcript history for a stateful session.
    func statefulContext(conversationID: UUID, dropLastUser: Bool) async throws -> StatefulTranscriptContext
}

protocol ToolLoopContinuingLlmCapability: LlmCapability {
    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent>
}

protocol StatefulToolLoopContinuingLlmCapability: StatefulLlmCapability {
    func continueTurnEventsAfterToolResults(
        conversationID: UUID,
        responseID: UUID,
        params: LLMParams?,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent>
}

extension LlmCapability {
    var transportConnection: (any TransportConnection)? { nil }
    func modelListError(for requestID: UUID) async -> String? { nil }
    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        let result = try await createResponse(request)
        return AsyncStream { continuation in
            continuation.yield(InferenceEvent(result: result))
            continuation.finish()
        }
    }
    func resumeResponse(_ request: LlmResponseResumeRequest) async throws -> LlmResponseResult {
        throw ProviderError.operationFailed("Response resume not supported")
    }
    func unloadModel(_ modelID: String) async throws {
        _ = modelID
    }
}

extension StatefulLlmCapability {
    func sendTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> AsyncStream<InferenceEvent> {
        let result = try await sendTurn(
            conversationID: conversationID,
            responseID: responseID,
            userText: userText,
            params: params
        )
        return AsyncStream { continuation in
            continuation.yield(InferenceEvent(result: result))
            continuation.finish()
        }
    }
}

extension ToolLoopContinuingLlmCapability {
    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = request
        _ = promptEnvelope
        _ = rounds
        throw ProviderError.operationFailed("Tool loop continuation not supported")
    }
}

extension StatefulToolLoopContinuingLlmCapability {
    func continueTurnEventsAfterToolResults(
        conversationID: UUID,
        responseID: UUID,
        params: LLMParams?,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        _ = conversationID
        _ = responseID
        _ = params
        _ = rounds
        throw ProviderError.operationFailed("Tool loop continuation not supported")
    }
}
