import Foundation

enum SttResourceHealth: Equatable, Sendable {
    case ready
    case requiresProvisioning
    case unavailable
}

struct SttModelListRequest: Equatable, Sendable {
    var requestID: UUID

    init(requestID: UUID) {
        self.requestID = requestID
    }
}

struct SttTranscriptionRequest: Equatable, Sendable {
    var modelID: String
    var params: STTParams
    var languageCode: String?

    init(
        modelID: String,
        params: STTParams = STTParams(),
        languageCode: String? = nil
    ) {
        self.modelID = modelID
        self.params = params
        self.languageCode = languageCode
    }
}

struct SttStartCommand: Equatable, Sendable {
    var request: SttTranscriptionRequest
    var generation: UInt64

    init(
        request: SttTranscriptionRequest,
        generation: UInt64
    ) {
        self.request = request
        self.generation = generation
    }
}

protocol SttCapability: Sendable {
    var modelProvisioning: ModelProvisioning? { get }
    var supportedLanguages: [String]? { get }

    func health(resourceID: String) async throws -> SttResourceHealth
    func listModels(_ request: SttModelListRequest) async throws
    func startTranscribe(_ command: SttStartCommand) async throws
    func endTranscribe() async
    func pauseTranscribe() async throws
    func resumeTranscribe() async throws
    func setInputSuppressed(_ isSuppressed: Bool) async
    func events() -> AsyncStream<SttSessionEvent>
}

extension SttCapability {
    var supportedLanguages: [String]? { nil }
    func health(resourceID: String) async throws -> SttResourceHealth {
        throw AppError(
            code: .stt(.capabilityUnavailable),
            details: AppErrorDetails(["resource_id": resourceID])
        )
    }
    func pauseTranscribe() async throws {}
    func resumeTranscribe() async throws {}
    func setInputSuppressed(_ isSuppressed: Bool) async {}
}
