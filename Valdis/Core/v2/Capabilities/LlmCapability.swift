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
    var metadata: [String: JSONValue]

    init(
        conversationID: UUID,
        responseID: UUID,
        prompt: String,
        modelID: String,
        metadata: [String: JSONValue] = [:]
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.prompt = prompt
        self.modelID = modelID
        self.metadata = metadata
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
    func createResponse(_ request: LlmInferenceRequest) async throws
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws
    func events() -> AsyncStream<LlmSessionEvent>
}
