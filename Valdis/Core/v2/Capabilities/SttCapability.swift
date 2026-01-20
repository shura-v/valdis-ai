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
    var languageCode: String?

    init(
        transcriptionID: UUID,
        modelID: String,
        params: STTParams = STTParams(),
        languageCode: String? = nil
    ) {
        self.transcriptionID = transcriptionID
        self.modelID = modelID
        self.params = params
        self.languageCode = languageCode
    }
}

protocol SttCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }
    var supportedLanguages: [String]? { get }

    func listModels(_ request: SttModelListRequest) async throws
    func startTranscribe(_ request: SttTranscriptionRequest) async throws
    func endTranscribe(transcriptionID: UUID) async throws
    func pauseTranscribe(transcriptionID: UUID) async throws
    func resumeTranscribe(transcriptionID: UUID) async throws
    func setInputSuppressed(_ isSuppressed: Bool) async
    func events() -> AsyncStream<SttSessionEvent>
}

extension SttCapability {
    var supportedLanguages: [String]? { nil }
    func pauseTranscribe(transcriptionID _: UUID) async throws {}
    func resumeTranscribe(transcriptionID _: UUID) async throws {}
    func setInputSuppressed(_ isSuppressed: Bool) async {}
}
