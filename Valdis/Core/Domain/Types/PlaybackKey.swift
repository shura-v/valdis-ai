import Foundation

struct PlaybackKey: Equatable, Sendable {
    var conversationID: UUID?
    var interaction: ChatInteractionMode = .text
    var messageID: UUID?
    var text: String?
}
