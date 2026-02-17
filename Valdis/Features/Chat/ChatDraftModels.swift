import Foundation

struct DraftAttachmentRef: Equatable, Sendable, Identifiable {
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
    var text: String
    var attachments: [DraftAttachmentRef]

    init(text: String, attachments: [DraftAttachmentRef] = []) {
        self.text = text
        self.attachments = attachments
    }

    static let empty = ComposerDraft(text: "", attachments: [])
}

enum ChatDraftKey: Hashable, Sendable {
    case existing(UUID)
    case newConversation
}
