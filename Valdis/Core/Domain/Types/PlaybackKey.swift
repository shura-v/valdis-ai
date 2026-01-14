import Foundation

struct PlaybackKey: Equatable, Sendable {
    var conversationID: UUID?
    var surface: ChatSurface = .messages
    var messageID: UUID?
    var text: String?
}
