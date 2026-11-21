import Foundation
import SwiftData

enum AppSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static let models: [any PersistentModel.Type] = [
        AppSchemaV3.Conversation.self,
        Message.self,
        Attachment.self,
        AppSchemaV5.ProviderInstance.self,
        RoleSelection.self,
        AppSchemaV5.LastInstance.self,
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
