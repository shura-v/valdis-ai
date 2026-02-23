import Foundation

extension ChatRootFeature {
    struct AttachmentIntakeReport: Equatable, Sendable {
        enum Source: Equatable, Sendable {
            case gallery
            case camera
            case fileImporter
            case paste
            case dragAndDrop
        }

        var source: Source
        var added: [AttachmentRef]
        var skippedCount: Int
        var jobId: UUID

        init(
            source: Source,
            added: [AttachmentRef],
            skippedCount: Int,
            jobId: UUID
        ) {
            self.source = source
            self.added = added
            self.skippedCount = skippedCount
            self.jobId = jobId
        }
    }
}
