import Foundation

struct SttModelSupportResponseEvent: Equatable, Sendable {
    var requestID: UUID
    var support: STTModelSupport

    init(requestID: UUID, support: STTModelSupport) {
        self.requestID = requestID
        self.support = support
    }
}

struct SttTranscriptionStreamEvent: Equatable, Sendable {
    var generation: UInt64
    var payload: TranscriptionEvent

    init(generation: UInt64, payload: TranscriptionEvent) {
        self.generation = generation
        self.payload = payload
    }
}

enum SttSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(RealtimeSessionDisconnection)
    case error(RealtimeErrorPayload)
    case modelSupportResponse(SttModelSupportResponseEvent)
    case transcription(SttTranscriptionStreamEvent)
}
