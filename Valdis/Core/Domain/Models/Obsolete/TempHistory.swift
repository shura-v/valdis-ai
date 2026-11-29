import Foundation
import SwiftData

// V1 and V2 register this top-level type in their historical schemas.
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
