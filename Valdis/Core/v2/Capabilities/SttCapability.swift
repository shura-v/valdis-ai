import Foundation

struct SttModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

protocol SttCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }

    func listModels(_ request: SttModelListRequest) async throws
    func startTranscribe(transcriptionID: UUID) async throws
    func endTranscribe(transcriptionID: UUID) async throws
    func events() -> AsyncStream<SttSessionEvent>
}
