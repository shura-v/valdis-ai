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
    var transcriptionID: UUID
    var event: TranscriptionEvent

    init(transcriptionID: UUID, event: TranscriptionEvent) {
        self.transcriptionID = transcriptionID
        self.event = event
    }
}

enum SttSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(RealtimeSessionDisconnection)
    case error(RealtimeErrorPayload)
    case modelSupportResponse(SttModelSupportResponseEvent)
    case transcription(SttTranscriptionStreamEvent)
}
