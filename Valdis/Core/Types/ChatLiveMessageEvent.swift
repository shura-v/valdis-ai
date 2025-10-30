import Foundation

enum ChatLiveMessageEvent: Equatable, Sendable {
    case created(MessageDTO)
    case updated(MessageDTO)
    case deleted(UUID)
}
