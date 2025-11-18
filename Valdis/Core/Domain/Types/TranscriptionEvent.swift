import Foundation

enum TranscriptionEvent: Equatable, Sendable {
    case partial(Snapshot)
    case final(Snapshot)
    case error(String)
    case finished

    struct Snapshot: Equatable, Sendable {
        var text: String
        var segments: [Segment]
        var languageCode: String?

        init(text: String, segments: [Segment], languageCode: String?) {
            self.text = text
            self.segments = segments
            self.languageCode = languageCode
        }
    }

    struct Segment: Equatable, Sendable, Identifiable {
        var id: Int
        var start: Float
        var end: Float
        var text: String
        var noSpeechProbability: Float

        init(
            id: Int,
            start: Float,
            end: Float,
            text: String,
            noSpeechProbability: Float
        ) {
            self.id = id
            self.start = start
            self.end = end
            self.text = text
            self.noSpeechProbability = noSpeechProbability
        }
    }
}
