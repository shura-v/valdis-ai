import Foundation

enum TranscriptionEvent: Equatable, Sendable {
    case started
    case transcriptedSegments(Snapshot)
    case error(String)
    case finished

    struct Snapshot: Equatable, Sendable {
        var transcripts: [Segment]
        var languageCode: String?

        var text: String {
            transcripts.map(\.text).joined(separator: " ")
        }
    }

    struct Segment: Equatable, Sendable, Identifiable {
        var id: Int
        var text: String

        init(
            id: Int,
            text: String,
        ) {
            self.id = id
            self.text = text
        }
    }
}
