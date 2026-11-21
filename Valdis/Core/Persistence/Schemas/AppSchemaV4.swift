import Foundation
import SwiftData

enum AppSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static let models: [any PersistentModel.Type] = [
        AppSchemaV4.Conversation.self,
        Message.self,
        Attachment.self,
        AppSchemaV5.ProviderInstance.self,
        RoleSelection.self,
        AppSchemaV5.LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        HistoryState.self,
    ]

    @Model final class Conversation {
        var id: UUID = IdGenerator.null
        var title: String? = nil
        var createdAt: Date = Date()
        var metadataJSON: Data = Data()
        var lastActivityAt: Date = Date()
        var lastErrorMessage: String = ""
        var isSoftDeleted: Bool = false
        var stateRaw: String = ConversationStateCase.idle.rawValue
        var stateErrorTypeRaw: String = ""

        init() {}
    }
}
