import Foundation

struct AttachmentUploadAckPayload: Codable, Equatable, Sendable {
    let attachment_id: UUID
}
