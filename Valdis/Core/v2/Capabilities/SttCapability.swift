import Foundation

struct SttModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct SttTranscriptionRequest: Equatable, Sendable {
    var transcriptionID: UUID
    var params: STTParams?

    init(transcriptionID: UUID, params: STTParams? = nil) {
        self.transcriptionID = transcriptionID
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
