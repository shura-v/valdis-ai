import Foundation
import SwiftData

enum AppSchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        Attachment.self,
        AppSchemaV6.ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        HistoryState.self,
    ]

    @Model final class ProviderInstance {
        var id: UUID = IdGenerator.null
        var capabilityRaw: String = Capability.llm.rawValue
        var providerKindRaw: String = ProviderKind.http.rawValue
        var apiTypeRaw: String = ""
        var authKindRaw: String = AuthKind.none.rawValue
        var label: String = ""
        var baseURL: String = ""
        var keychainRef: String = ""
        var createdAt: Date = Date.init()
        var updatedAt: Date = Date.init()
        var metadataJSON: Data = Data()

        init() {}
    }
}
