import Foundation

enum TranscriptionEvent: Equatable, Sendable {
    case started
    case transcriptedSegments(Snapshot)
    case error(CapabilityError)
    case finished

    struct Snapshot: Equatable, Sendable {
        var transcripts: [Segment]
        var languageCode: String?

        var text: String {
            transcripts.map(\.text).joined(separator: " ")
        }
    }

    struct Segment: Equatable, Sendable, Identifiable {
        var id: UUID = UUID()
        var text: String
    }
}
