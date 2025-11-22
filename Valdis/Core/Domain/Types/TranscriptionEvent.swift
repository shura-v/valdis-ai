import Foundation

enum TranscriptionEvent: Equatable, Sendable {
    case partial(Snapshot)
    case final(Snapshot)
    case error(String)
    case finished

    struct Snapshot: Equatable, Sendable {
        var confirmedSegments: [Segment]
        var pendingSegments: [Segment]
        var languageCode: String?

        init(
            confirmedSegments: [Segment],
            pendingSegments: [Segment],
            languageCode: String?
        ) {
            self.confirmedSegments = confirmedSegments
            self.pendingSegments = pendingSegments
            self.languageCode = languageCode
        }

        var confirmedText: String {
            confirmedSegments.map(\.text).joined()
        }

        var pendingText: String {
            pendingSegments.map(\.text).joined()
        }

        var displayText: String {
            confirmedText + pendingText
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
