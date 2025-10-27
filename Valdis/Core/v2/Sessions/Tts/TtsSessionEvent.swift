import Foundation

struct TtsVoiceListResponseEvent: Equatable, Sendable {
    var requestID: UUID
    var voices: [TTSVoice]

    init(requestID: UUID, voices: [TTSVoice]) {
        self.requestID = requestID
        self.voices = voices
    }
}

enum TtsSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case error(ServerBackedErrorEvent)
    case voiceListResponse(TtsVoiceListResponseEvent)
}
