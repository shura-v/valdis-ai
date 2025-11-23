import Foundation

struct SttModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct SttTranscriptionRequest: Equatable, Sendable {
    var transcriptionID: UUID
    var modelID: String
    var params: STTParams

    init(transcriptionID: UUID, modelID: String, params: STTParams) {
        self.transcriptionID = transcriptionID
        self.modelID = modelID
        self.params = params
    }
}

protocol SttCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }

    func listModels(_ request: SttModelListRequest) async throws
    func startTranscribe(_ request: SttTranscriptionRequest) async throws
    func endTranscribe(transcriptionID: UUID) async throws
    func events() -> AsyncStream<SttSessionEvent>
}
