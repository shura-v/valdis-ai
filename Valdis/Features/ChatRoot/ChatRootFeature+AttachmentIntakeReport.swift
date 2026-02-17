import Foundation

extension ChatRootFeature {
    struct AttachmentIntakeReport: Equatable, Sendable {
        enum Source: Equatable, Sendable {
            case gallery
            case camera
            case fileImporter
        }

        var source: Source
        var added: [DraftAttachmentRef]
        var skippedCount: Int
        var draftKey: ChatDraftKey

        init(
            source: Source,
            added: [DraftAttachmentRef],
            skippedCount: Int,
            draftKey: ChatDraftKey = .newConversation
        ) {
            self.source = source
            self.added = added
            self.skippedCount = skippedCount
            self.draftKey = draftKey
        }
    }
}
