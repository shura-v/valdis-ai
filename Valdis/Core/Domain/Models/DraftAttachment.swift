import Foundation
import SwiftData

enum DraftAttachmentKind: String, Codable, CaseIterable, Sendable {
    case image
}

@Model
final class DraftAttachment {
    var id: UUID = IdGenerator.null
    var kindRaw: String = DraftAttachmentKind.image.rawValue
    var mimeType: String = ""
    var width: Int = 0
    var height: Int = 0
    var byteSize: Int64 = 0
    var sha256: String = ""
    var originalRelativePath: String = ""
    var previewRelativePath: String = ""
    var createdAt: Date = Date()
    var orderIndex: Int = 0
    var caption: String = ""

    var kind: DraftAttachmentKind {
        get { DraftAttachmentKind(rawValue: kindRaw) ?? .image }
        set { kindRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        kind: DraftAttachmentKind = .image,
        mimeType: String,
        width: Int,
        height: Int,
        byteSize: Int64,
        sha256: String = "",
        originalRelativePath: String,
        previewRelativePath: String = "",
        createdAt: Date,
        orderIndex: Int,
        caption: String = ""
    ) {
        self.id = id
        self.kindRaw = kind.rawValue
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.sha256 = sha256
        self.originalRelativePath = originalRelativePath
        self.previewRelativePath = previewRelativePath
        self.createdAt = createdAt
        self.orderIndex = orderIndex
        self.caption = caption
    }
}

struct DraftAttachmentSnapshot: Sendable, Identifiable, Equatable {
    let id: UUID
    let kind: DraftAttachmentKind
    let mimeType: String
    let width: Int
    let height: Int
    let byteSize: Int64
    let sha256: String
    let originalRelativePath: String
    let previewRelativePath: String
    let createdAt: Date
    let orderIndex: Int
    let caption: String

    init(
        id: UUID,
        kind: DraftAttachmentKind = .image,
        mimeType: String,
        width: Int,
        height: Int,
        byteSize: Int64,
        sha256: String = "",
        originalRelativePath: String,
        previewRelativePath: String = "",
        createdAt: Date,
        orderIndex: Int,
        caption: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.sha256 = sha256
        self.originalRelativePath = originalRelativePath
        self.previewRelativePath = previewRelativePath
        self.createdAt = createdAt
        self.orderIndex = orderIndex
        self.caption = caption
    }
}

extension DraftAttachment {
    func toSnapshot() -> DraftAttachmentSnapshot {
        DraftAttachmentSnapshot(
            id: id,
            kind: kind,
            mimeType: mimeType,
            width: width,
            height: height,
            byteSize: byteSize,
            sha256: sha256,
            originalRelativePath: originalRelativePath,
            previewRelativePath: previewRelativePath,
            createdAt: createdAt,
            orderIndex: orderIndex,
            caption: caption
        )
    }
}

extension DraftAttachmentSnapshot {
    func toModel() -> DraftAttachment {
        DraftAttachment(
            id: id,
            kind: kind,
            mimeType: mimeType,
            width: width,
            height: height,
            byteSize: byteSize,
            sha256: sha256,
            originalRelativePath: originalRelativePath,
            previewRelativePath: previewRelativePath,
            createdAt: createdAt,
            orderIndex: orderIndex,
            caption: caption
        )
    }
}
