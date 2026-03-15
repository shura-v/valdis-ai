import Foundation
import SwiftData

// Historical temp-history models kept only for legacy schema identity in V1/V2.
@Model
final class TempMessage {
    var id: UUID = IdGenerator.null
    var conversationId: UUID = IdGenerator.null
    var roleRaw: String = MessageRole.user.rawValue
    var originRaw: String = MessageOrigin.text.rawValue
    var text: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var isAcknowledged: Bool = false
    var metadataJSON: Data = Data()

    init() {}
}

@Model
final class TempConversation {
    var id: UUID = IdGenerator.null
    var title: String? = nil
    var createdAt: Date = Date()
    var lastActivityAt: Date = Date()
    var stateRaw: String = ConversationStateCase.idle.rawValue
    var stateErrorTypeRaw: String = ""
    var metadataJSON: Data = Data()

    init() {}
}
