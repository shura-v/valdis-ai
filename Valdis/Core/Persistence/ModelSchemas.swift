import Foundation
import SwiftData

enum AppSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        AppSchemaV1.Message.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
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

enum AppSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static let models: [any PersistentModel.Type] = [
        Conversation.self,
        AppSchemaV2.Message.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        TempConversation.self,
        AppSchemaV2.TempMessage.self,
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
        AppSchemaV3.TempMessage.self,
        HistoryState.self,
    ]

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
}

enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV2.self, AppSchemaV3.self]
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

                    let durableMessages = try context.fetch(FetchDescriptor<Message>())
                    var durableMessageIDs = Set<UUID>()
                    var maxSeqByConversation: [UUID: Int] = [:]
                    for durable in durableMessages {
                        durableMessageIDs.insert(durable.id)
                        let currentMax = maxSeqByConversation[durable.conversationId] ?? Int.min
                        maxSeqByConversation[durable.conversationId] = max(currentMax, durable.seq)
                    }

                    let tempMessages = try context.fetch(FetchDescriptor<AppSchemaV3.TempMessage>())
                        .sorted {
                            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                            if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
                            return $0.id.uuidString < $1.id.uuidString
                        }

                    for temp in tempMessages {
                        if durableMessageIDs.contains(temp.id) {
                            context.delete(temp)
                            continue
                        }

                        let conversationID = temp.conversationId
                        let conversationFetch = FetchDescriptor<Conversation>(
                            predicate: #Predicate { $0.id == conversationID }
                        )
                        if try context.fetch(conversationFetch).first == nil {
                            context.insert(
                                Conversation(
                                    id: conversationID,
                                    title: nil,
                                    createdAt: temp.createdAt,
                                    lastActivityAt: temp.updatedAt,
                                    state: .idle
                                )
                            )
                        }

                        let nextSeq = (maxSeqByConversation[conversationID] ?? -1) + 1
                        maxSeqByConversation[conversationID] = nextSeq

                        let role = MessageRole(rawValue: temp.roleRaw) ?? .user
                        let origin = MessageOrigin(rawValue: temp.originRaw) ?? .text
                        let durable = Message(
                            id: temp.id,
                            conversationId: conversationID,
                            seq: nextSeq,
                            isSoftDeleted: false,
                            role: role,
                            kind: .chat,
                            origin: origin,
                            text: temp.text,
                            createdAt: temp.createdAt,
                            updatedAt: temp.updatedAt,
                            attachmentIDs: []
                        )
                        durable.metadataJSON = temp.metadataJSON
                        context.insert(durable)
                        durableMessageIDs.insert(durable.id)
                        context.delete(temp)
                    }

                    if context.hasChanges {
                        try context.save()
                    }
                }
            ),
        ]
    }
}
