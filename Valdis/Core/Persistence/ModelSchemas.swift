import Foundation
import SwiftData

enum AppSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        AppSchemaV1.InstallableResource.self,
        TempConversation.self,
        TempMessage.self,
        HistoryState.self,
    ]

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

enum AppSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        TempConversation.self,
        TempMessage.self,
        HistoryState.self,
    ]
}

enum AppSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        Attachment.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        TempConversation.self,
        TempMessage.self,
        HistoryState.self,
    ]
}

enum AppSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        Message.self,
        Attachment.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        TempConversation.self,
        TempMessage.self,
        HistoryState.self,
    ]
}

enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV2.self, AppSchemaV3.self, AppSchemaV4.self]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV2.self),
            .custom(
                fromVersion: AppSchemaV2.self,
                toVersion: AppSchemaV3.self,
                willMigrate: nil,
                didMigrate: { context in
                    let tempConversations = try context.fetch(FetchDescriptor<TempConversation>())
                    for temp in tempConversations {
                        let conversationId = temp.id
                        let durableFetch = FetchDescriptor<Conversation>(
                            predicate: #Predicate { $0.id == conversationId }
                        )
                        if let durable = try context.fetch(durableFetch).first {
                            if durable.title == nil,
                               let tempTitle = temp.title,
                               tempTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                                durable.title = tempTitle
                            }
                            if temp.createdAt < durable.createdAt {
                                durable.createdAt = temp.createdAt
                            }
                            if temp.lastActivityAt > durable.lastActivityAt {
                                durable.lastActivityAt = temp.lastActivityAt
                            }
                            if durable.state == .idle {
                                durable.state = temp.state
                            }
                        } else {
                            context.insert(
                                Conversation(
                                    id: temp.id,
                                    title: temp.title,
                                    createdAt: temp.createdAt,
                                    lastActivityAt: temp.lastActivityAt,
                                    state: temp.state
                                )
                            )
                        }
                        context.delete(temp)
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                }
            ),
            .lightweight(fromVersion: AppSchemaV3.self, toVersion: AppSchemaV4.self),
        ]
    }
}
