import Foundation

struct LlmModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct LlmInferenceRequest: Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var prompt: String
    var modelID: String
    var params: LLMParams?

    init(
        conversationID: UUID,
        responseID: UUID,
        prompt: String,
        modelID: String,
        params: LLMParams? = nil
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.prompt = prompt
        self.modelID = modelID
        self.params = params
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

protocol LlmCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }
    var conversationsFacet: LlmConversationsFacet? { get }

    func listModels(_ request: LlmModelListRequest) async throws
    func createResponse(_ request: LlmInferenceRequest) async throws -> AsyncStream<LlmSessionEvent>
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws
    func events() -> AsyncStream<LlmSessionEvent>
}
