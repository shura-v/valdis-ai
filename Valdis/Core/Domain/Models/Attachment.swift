import Foundation
import SwiftData

enum AttachmentKind: String, Codable, CaseIterable, Sendable {
    case image
}

struct AttachmentOwner: Sendable, Equatable {
    var messageId: UUID

    static let draft = AttachmentOwner(messageId: IdGenerator.null)

    var isDraft: Bool {
        messageId == IdGenerator.null
    }

    static func message(_ id: UUID) -> Self {
        .init(messageId: id)
    }
}

@Model
final class Attachment {
    var id: UUID = IdGenerator.null
    var kindRaw: String = AttachmentKind.image.rawValue
    @Attribute(originalName: "ownerId") var messageId: UUID = IdGenerator.null
    var mimeType: String = ""
    var width: Int = 0
    var height: Int = 0
    var byteSize: Int64 = 0
    var sha256: String = ""
    var originalRelativePath: String = ""
    var previewRelativePath: String = ""
    var createdAt: Date = Date()
    var caption: String = ""

    var kind: AttachmentKind {
        get { AttachmentKind(rawValue: kindRaw) ?? .image }
        set { kindRaw = newValue.rawValue }
    }

    var owner: AttachmentOwner {
        get { AttachmentOwner(messageId: messageId) }
        set { messageId = newValue.messageId }
    }

    init(
        id: UUID = UUID(),
        kind: AttachmentKind = .image,
        owner: AttachmentOwner = .draft,
        mimeType: String,
        width: Int,
        height: Int,
        byteSize: Int64,
        sha256: String = "",
        originalRelativePath: String,
        previewRelativePath: String = "",
        createdAt: Date,
        caption: String = ""
    ) {
        self.id = id
        self.kindRaw = kind.rawValue
        self.messageId = owner.messageId
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.sha256 = sha256
        self.originalRelativePath = originalRelativePath
        self.previewRelativePath = previewRelativePath
        self.createdAt = createdAt
        self.caption = caption
    }
}

struct AttachmentSnapshot: Sendable, Identifiable, Equatable {
    let id: UUID
    let kind: AttachmentKind
    let owner: AttachmentOwner
    let mimeType: String
    let width: Int
    let height: Int
    let byteSize: Int64
    let sha256: String
    let originalRelativePath: String
    let previewRelativePath: String
    let createdAt: Date
    let caption: String

    init(
        id: UUID,
        kind: AttachmentKind = .image,
        owner: AttachmentOwner = .draft,
        mimeType: String,
        width: Int,
        height: Int,
        byteSize: Int64,
        sha256: String = "",
        originalRelativePath: String,
        previewRelativePath: String = "",
        createdAt: Date,
        caption: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.owner = owner
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.sha256 = sha256
        self.originalRelativePath = originalRelativePath
        self.previewRelativePath = previewRelativePath
        self.createdAt = createdAt
        self.caption = caption
    }
}

extension Attachment {
    func toSnapshot() -> AttachmentSnapshot {
        AttachmentSnapshot(
            id: id,
            kind: kind,
            owner: owner,
            mimeType: mimeType,
            width: width,
            height: height,
            byteSize: byteSize,
            sha256: sha256,
            originalRelativePath: originalRelativePath,
            previewRelativePath: previewRelativePath,
            createdAt: createdAt,
            caption: caption
        )
    }
}

extension AttachmentSnapshot {
    func toModel() -> Attachment {
        Attachment(
            id: id,
            kind: kind,
            owner: owner,
            mimeType: mimeType,
            width: width,
            height: height,
            byteSize: byteSize,
            sha256: sha256,
            originalRelativePath: originalRelativePath,
            previewRelativePath: previewRelativePath,
            createdAt: createdAt,
            caption: caption
        )
    }
}
