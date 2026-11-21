import Foundation
import SwiftData

enum AppSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        Attachment.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        HistoryState.self,
    ]

    // Shared by every pre-HTTP schema, including the history promotion checkpoint.
    @Model final class ProviderInstance {
        var id: UUID = IdGenerator.null
        var capabilityRaw: String = "llm"
        var providerKindRaw: String = "ollama"
        var authKindRaw: String = "none"
        var label: String = ""
        var baseURL: String = ""
        var keychainRef: String = ""
        var createdAt: Date = Date.init()
        var updatedAt: Date = Date.init()
        var paramsData: Data? = nil
        var metadataJSON: Data = Data()

        init() {}
    }

    @Model final class LastInstance {
        var id: UUID = IdGenerator.null
        var capabilityRaw: String = "llm"
        var providerKindRaw: String = "ollama"
        var lastInstanceId: UUID = IdGenerator.null
        var metadataJSON: Data = Data()
        var updatedAt: Date = Date.init()

        init() {}
    }
}
