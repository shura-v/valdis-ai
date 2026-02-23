import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AttachmentOutputStorage {
    struct SaveInput: Sendable {
        let bytes: Data
        let attachmentID: UUID
    }

    static func persistImages(
        _ images: [SaveInput],
        conversationID: UUID,
        createdAt: Date,
        storageAttachments: StorageAttachmentsClient
    ) async throws -> [UUID] {
        guard images.isEmpty == false else { return [] }
        guard let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: true) else {
            throw ProviderError.operationFailed("Attachment storage root unavailable")
        }

        var attachmentIDs: [UUID] = []
        attachmentIDs.reserveCapacity(images.count)
        var persistedSnapshots: [AttachmentSnapshot] = []
        persistedSnapshots.reserveCapacity(images.count)
        var writtenFileURLs: [URL] = []
        writtenFileURLs.reserveCapacity(images.count)

        do {
            for image in images {
                guard image.bytes.isEmpty == false else {
                    throw ProviderError.operationFailed("Provider returned empty image payload")
                }
                let metadata = inferImageMetadata(from: image.bytes)
                let mimeType = normalizedMIMEType(
                    preferred: metadata.mimeType,
                    fallback: nil
                )
                let fileExtension = preferredExtension(
                    mimeType: mimeType,
                    fallback: metadata.fileExtension
                )

                let relativePath = "images/\(image.attachmentID.uuidString.lowercased()).\(fileExtension)"
                let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
                do {
                    try ensureParentDirectory(for: fileURL)
                    try image.bytes.write(to: fileURL, options: .atomic)
                    writtenFileURLs.append(fileURL)
                } catch {
                    throw ProviderError.operationFailed("Failed to save provider output image")
                }

                let snapshot = AttachmentSnapshot(
                    id: image.attachmentID,
                    conversationId: conversationID,
                    kind: .image,
                    mimeType: mimeType,
                    width: metadata.width,
                    height: metadata.height,
                    byteSize: Int64(image.bytes.count),
                    sha256: sha256Hex(image.bytes),
                    originalRelativePath: relativePath,
                    previewRelativePath: "",
                    createdAt: createdAt,
                    caption: ""
                )
                try await storageAttachments.upsert(snapshot)
                persistedSnapshots.append(snapshot)
                attachmentIDs.append(image.attachmentID)
            }
        } catch {
            if persistedSnapshots.isEmpty == false {
                try? await storageAttachments.deleteMany(persistedSnapshots.map(\.id))
            }
            AttachmentFileCleanup.removeFiles(for: persistedSnapshots)
            for fileURL in writtenFileURLs {
                try? FileManager.default.removeItem(at: fileURL)
            }
            throw error
        }

        return attachmentIDs
    }
}

private extension AttachmentOutputStorage {
    struct InferredImageMetadata: Sendable {
        let mimeType: String?
        let fileExtension: String?
        let width: Int
        let height: Int
    }

    static func inferImageMetadata(from bytes: Data) -> InferredImageMetadata {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
            return InferredImageMetadata(
                mimeType: nil,
                fileExtension: nil,
                width: 0,
                height: 0
            )
        }
        let utType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]

        return InferredImageMetadata(
            mimeType: utType?.preferredMIMEType,
            fileExtension: utType?.preferredFilenameExtension,
            width: properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
            height: properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        )
    }

    static func normalizedMIMEType(preferred: String?, fallback: String?) -> String {
        let preferred = preferred?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let preferred, preferred.isEmpty == false {
            return preferred
        }
        let fallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let fallback, fallback.isEmpty == false {
            return fallback
        }
        return "application/octet-stream"
    }

    static func preferredExtension(mimeType: String, fallback: String?) -> String {
        if let fallback, fallback.isEmpty == false {
            return fallback
        }
        switch mimeType {
        case "image/jpeg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/webp":
            return "webp"
        case "image/heic":
            return "heic"
        default:
            return "bin"
        }
    }

    static func ensureParentDirectory(for fileURL: URL) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
