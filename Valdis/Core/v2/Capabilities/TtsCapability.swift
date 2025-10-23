import Foundation

struct TtsModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct TtsSynthesisRequest: Equatable, Sendable {
    var synthesisID: UUID
    var text: String
    var voiceID: String
    var modelID: String
    var metadata: [String: JSONValue]

    init(
        synthesisID: UUID,
        text: String,
        voiceID: String,
        modelID: String,
        metadata: [String: JSONValue] = [:]
    ) {
        self.synthesisID = synthesisID
        self.text = text
        self.voiceID = voiceID
        self.modelID = modelID
        self.metadata = metadata
    }
}

struct TtsSynthesisCancellation: Equatable, Sendable {
    var synthesisID: UUID

    init(synthesisID: UUID) {
        self.synthesisID = synthesisID
    }
}

protocol TtsCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }

    func listModels(_ request: TtsModelListRequest) async throws
    func startSynthesis(_ request: TtsSynthesisRequest) async throws
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws
    func events() -> AsyncStream<TtsSessionEvent>
}
