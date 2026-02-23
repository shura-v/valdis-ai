import Foundation

extension ChatRootFeature {
    struct AttachmentIntakeReport: Equatable, Sendable {
        var added: [AttachmentRef]
        var skippedCount: Int
        var jobId: UUID

        init(
            added: [AttachmentRef],
            skippedCount: Int,
            jobId: UUID
        ) {
            self.added = added
            self.skippedCount = skippedCount
            self.jobId = jobId
        }
    }
}
