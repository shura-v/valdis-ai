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
    var modelID: String
    var languageCode: String?
    var params: TTSParams?

    init(
        synthesisID: UUID,
        text: String,
        modelID: String,
        languageCode: String? = nil,
        params: TTSParams? = nil
    ) {
        self.synthesisID = synthesisID
        self.text = text
        self.modelID = modelID
        self.languageCode = languageCode
        self.params = params
    }
}

struct TtsSynthesisCancellation: Equatable, Sendable {
    var synthesisID: UUID

    init(synthesisID: UUID) {
        self.synthesisID = synthesisID
    }
}

struct TtsPrewarmRequest: Equatable, Sendable {
    var modelID: String

    init(modelID: String) {
        self.modelID = modelID
    }
}

protocol TtsCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }
    var supportsPause: Bool { get }

    func supportedLanguages() async -> [String]?
    func listModels(_ request: TtsModelListRequest) async throws
    func prewarm(_ request: TtsPrewarmRequest) async throws
    func startSynthesis(_ request: TtsSynthesisRequest) async throws
    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws
    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws
    func events() -> AsyncStream<TtsSessionEvent>
}

extension TtsCapability {
    func prewarm(_ request: TtsPrewarmRequest) async throws {}
}
