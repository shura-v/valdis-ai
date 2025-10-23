import Foundation

struct SttModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct SttTranscriptionRequest: Equatable, Sendable {
    var transcriptionID: UUID
    var audioURL: URL
    var modelID: String
    var languageCode: String?
    var metadata: [String: JSONValue]

    init(
        transcriptionID: UUID,
        audioURL: URL,
        modelID: String,
        languageCode: String? = nil,
        metadata: [String: JSONValue] = [:]
    ) {
        self.transcriptionID = transcriptionID
        self.audioURL = audioURL
        self.modelID = modelID
        self.languageCode = languageCode
        self.metadata = metadata
    }
}

struct SttTranscriptionCancellation: Equatable, Sendable {
    var transcriptionID: UUID

    init(transcriptionID: UUID) {
        self.transcriptionID = transcriptionID
    }
}

protocol SttCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }

    func listModels(_ request: SttModelListRequest) async throws
    func startTranscription(_ request: SttTranscriptionRequest) async throws
    func cancelTranscription(_ cancellation: SttTranscriptionCancellation) async throws
    func events() -> AsyncStream<SttSessionEvent>
}
