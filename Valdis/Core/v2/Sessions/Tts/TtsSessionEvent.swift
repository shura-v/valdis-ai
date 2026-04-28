import Foundation

enum TtsPlaybackState: Equatable, Sendable {
    case idle
    case preparing
    case speaking
    case stopping
}

struct TtsVoiceListResponseEvent: Equatable, Sendable {
    var requestID: UUID
    var voices: [TTSVoice]

    init(requestID: UUID, voices: [TTSVoice]) {
        self.requestID = requestID
        self.voices = voices
    }
}

struct TtsPlaybackStreamEvent: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        case started
        case finished
        case cancelled
    }

    var synthesisID: UUID
    var event: Event

    init(synthesisID: UUID, event: Event) {
        self.synthesisID = synthesisID
        self.event = event
    }
}

enum TtsSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(RealtimeSessionDisconnection)
    case error(RealtimeErrorPayload)
    case voiceListResponse(TtsVoiceListResponseEvent)
    case playbackStateChanged(TtsPlaybackState)
    case playback(TtsPlaybackStreamEvent)
    case amplitude(Double)
}
