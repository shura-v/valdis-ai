import Foundation

struct AttachmentRef: Equatable, Sendable, Identifiable {
    enum UIStatus: Equatable, Sendable {
        case ready
    }

    var id: UUID
    var status: UIStatus

    init(id: UUID, status: UIStatus = .ready) {
        self.id = id
        self.status = status
    }
}

struct ComposerDraft: Equatable, Sendable {
    static let maxAttachmentCount = 10

    var text: String
    var attachments: [AttachmentRef]
    var initialAttachments: [UUID]
    var markedDeleted: Set<UUID>

    init(
        text: String,
        attachments: [AttachmentRef] = [],
        initialAttachments: [UUID] = [],
        markedDeleted: Set<UUID> = []
    ) {
        self.text = text
        self.attachments = attachments
        self.initialAttachments = initialAttachments
        self.markedDeleted = markedDeleted
    }

    static let empty = ComposerDraft(text: "", attachments: [])
}

enum ChatDraftKey: Hashable, Sendable {
    case existing(UUID)
    case newConversation
}

extension ChatDraftKey {
    var conversationID: UUID {
        switch self {
        case let .existing(conversationID):
            return conversationID
        case .newConversation:
            return IdGenerator.null
        }
    }
}
