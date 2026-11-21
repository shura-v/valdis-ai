import Foundation
import SwiftData

enum AppSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        AppSchemaV1.Message.self,
        AppSchemaV5.ProviderInstance.self,
        RoleSelection.self,
        AppSchemaV5.LastInstance.self,
        LastResource.self,
        AppSchemaV1.InstallableResource.self,
        TempConversation.self,
        AppSchemaV1.TempMessage.self,
        HistoryState.self,
    ]

    @Model final class Message {
        var id: UUID = IdGenerator.null
        var conversationId: UUID = IdGenerator.null
        var seq: Int = 0
        var isSoftDeleted: Bool = false
        var roleRaw: String = MessageRole.user.rawValue
        var kindRaw: String = MessageKind.chat.rawValue
        var originRaw: String = MessageOrigin.text.rawValue
        var text: String = ""
        var metadataJSON: Data = Data()
        var createdAt: Date = Date()
        var updatedAt: Date = Date()

        init() {}
    }

    @Model final class TempMessage {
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

    @Model final class InstallableResource {
        var id: UUID = IdGenerator.null
        var capabilityRaw: String = Capability.stt.rawValue
        var providerKindRaw: String = ProviderKind.whisper.rawValue
        var resourceID: String = ""
        var localPath: String = ""
        var sizeBytes: Int64 = 0
        var metadataJSON: Data = Data()
        var updatedAt: Date = Date.init()

        init() {}
    }
}
