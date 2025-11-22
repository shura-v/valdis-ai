import Foundation

enum TranscriptionEvent: Equatable, Sendable {
    case preparing
    case snapshot(Snapshot)
    case error(String)
    case finished

    struct Snapshot: Equatable, Sendable {
        var confirmed: [Segment]
        var unconfirmed: [Segment]
        var languageCode: String?

        var confirmedText: String {
            confirmed.map(\.text).joined(separator: " ")
        }

        var pendingText: String {
            unconfirmed.map(\.text).joined(separator: " ")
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
