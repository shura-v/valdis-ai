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
        AppSchemaV3.Conversation.self,
        Message.self,
        Attachment.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
        LastResource.self,
        InstallableResource.self,
        AppSchemaV3.TempConversation.self,
        AppSchemaV3.TempMessage.self,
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

        var state: ConversationState {
            get {
                switch ConversationStateCase(rawValue: stateRaw) {
                case .idle:
                    return .idle
                case .streaming:
                    return .streaming
                case .error:
                    return .error
                case nil:
                    if stateRaw == "sending" { return .idle }
                    return .idle
                }
            }
            set {
                switch newValue {
                case .idle:
                    stateRaw = ConversationStateCase.idle.rawValue
                    stateErrorTypeRaw = ""
                case .streaming:
                    stateRaw = ConversationStateCase.streaming.rawValue
                    stateErrorTypeRaw = ""
                case .error:
                    stateRaw = ConversationStateCase.error.rawValue
                    stateErrorTypeRaw = ""
                }
            }
        }

        init(
            id: UUID = UUID(),
            title: String? = nil,
            createdAt: Date = Date(),
            lastActivityAt: Date = Date(),
            lastErrorMessage: String = "",
            state: ConversationState = .idle,
            isSoftDeleted: Bool = false
        ) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
            self.lastErrorMessage = lastErrorMessage
            self.state = state
            self.isSoftDeleted = isSoftDeleted
        }
    }

    @Model final class TempConversation {
        var id: UUID = IdGenerator.null
        var title: String? = nil
        var createdAt: Date = Date()
        var lastActivityAt: Date = Date()
        var stateRaw: String = ConversationStateCase.idle.rawValue
        var stateErrorTypeRaw: String = ""
        var metadataJSON: Data = Data()

        var state: ConversationState {
            get {
                switch ConversationStateCase(rawValue: stateRaw) {
                case .idle:
                    return .idle
                case .streaming:
                    return .streaming
                case .error:
                    return .error
                case nil:
                    if stateRaw == "sending" { return .idle }
                    return .idle
                }
            }
            set {
                switch newValue {
                case .idle:
                    stateRaw = ConversationStateCase.idle.rawValue
                    stateErrorTypeRaw = ""
                case .streaming:
                    stateRaw = ConversationStateCase.streaming.rawValue
                    stateErrorTypeRaw = ""
                case .error:
                    stateRaw = ConversationStateCase.error.rawValue
                    stateErrorTypeRaw = ""
                }
            }
        }

        init(
            id: UUID = UUID(),
            title: String? = nil,
            createdAt: Date = Date(),
            lastActivityAt: Date = Date(),
            state: ConversationState = .idle
        ) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
            self.state = state
        }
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

enum AppSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static let models: [any PersistentModel.Type] = [
        AppSchemaV4.Conversation.self,
        Message.self,
        Attachment.self,
        ProviderInstance.self,
        RoleSelection.self,
        LastInstance.self,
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
}

func migratedAppErrorCodeRaw(from legacyStateErrorTypeRaw: String) -> String? {
    switch legacyStateErrorTypeRaw.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "unfinished_response", "unfinishedResponse":
        return AppErrorCode.inference(.streamEndedEarly).stableCode
    case "cancelled":
        return AppErrorCode.inference(.cancelled).stableCode
    case "capability_unavailable":
        return AppErrorCode.provider(.capabilityUnavailable).stableCode
    case "unsupported_language", "unsupportedLanguage":
        return AppErrorCode.inference(.unsupportedLanguage).stableCode
    case "guardrail_violation", "guardrailViolation":
        return AppErrorCode.inference(.guardrailViolation).stableCode
    case "rate_limited", "rateLimited":
        return AppErrorCode.inference(.rateLimited).stableCode
    case "concurrent_requests", "concurrentRequests":
        return AppErrorCode.inference(.concurrentRequests).stableCode
    case "assets_unavailable", "assetsUnavailable":
        return AppErrorCode.inference(.assetsUnavailable).stableCode
    case "decoding_failure", "decodingFailure":
        return AppErrorCode.inference(.decodingFailure).stableCode
    case "refusal":
        return AppErrorCode.inference(.refusal).stableCode
    case "unsupported_guide", "unsupportedGuide":
        return AppErrorCode.inference(.unsupportedGuide).stableCode
    case "failed":
        return AppErrorCode.unknown.stableCode
    default:
        return nil
    }
}

enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV2.self, AppSchemaV3.self, AppSchemaV4.self, AppSchemaV5.self]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV2.self),
            .custom(
                fromVersion: AppSchemaV2.self,
                toVersion: AppSchemaV3.self,
                willMigrate: nil,
                didMigrate: { context in
                    let tempConversations = try context.fetch(FetchDescriptor<AppSchemaV3.TempConversation>())
                    for temp in tempConversations {
                        let conversationId = temp.id
                        let durableFetch = FetchDescriptor<AppSchemaV3.Conversation>(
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
                                durable.stateRaw = temp.stateRaw
                                durable.stateErrorTypeRaw = temp.stateErrorTypeRaw
                            }
                        } else {
                            let durable = AppSchemaV3.Conversation(
                                id: temp.id,
                                title: temp.title,
                                createdAt: temp.createdAt,
                                lastActivityAt: temp.lastActivityAt,
                                state: .idle
                            )
                            durable.stateRaw = temp.stateRaw
                            durable.stateErrorTypeRaw = temp.stateErrorTypeRaw
                            context.insert(durable)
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
                        let conversationFetch = FetchDescriptor<AppSchemaV3.Conversation>(
                            predicate: #Predicate { $0.id == conversationID }
                        )
                        if try context.fetch(conversationFetch).first == nil {
                            context.insert(
                                AppSchemaV3.Conversation(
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
            .lightweight(fromVersion: AppSchemaV3.self, toVersion: AppSchemaV4.self),
            .custom(
                fromVersion: AppSchemaV4.self,
                toVersion: AppSchemaV5.self,
                willMigrate: nil,
                didMigrate: { context in
                    let conversations = try context.fetch(FetchDescriptor<Conversation>())
                    for conversation in conversations {
                        guard conversation.lastAppErrorCodeRaw.isEmpty,
                              let stableCode = migratedAppErrorCodeRaw(from: conversation.stateErrorTypeRaw)
                        else {
                            continue
                        }
                        conversation.lastAppErrorCodeRaw = stableCode
                    }

                    if context.hasChanges {
                        try context.save()
                    }
                }
            ),
        ]
    }
}
