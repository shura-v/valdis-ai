import Foundation

struct PlaybackKey: Equatable, Sendable {
    var conversationID: UUID?
    var interaction: ChatAudioInteraction = .text
    var messageID: UUID?
    var text: String?
}
