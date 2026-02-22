import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AttachmentDownloadClientError: Error, Equatable, Sendable {
    case unsupportedProviderKind
    case invalidBaseURL(String)
    case downloadRequestFailed(statusCode: Int)
    case attachmentStorageRootUnavailable
    case writeFailed
}

struct AttachmentDownloadClient: Sendable {
    var download: @Sendable (
        _ provider: ProviderSnapshot,
        _ conversationID: UUID,
        _ attachmentID: UUID
    ) async throws -> UUID
}

extension AttachmentDownloadClient {
    static let noop = Self { _, _, attachmentID in
        attachmentID
    }

    static func live(
        storageAttachments: StorageAttachmentsClient,
        keychain: KeychainClient = .live,
        session: URLSession = .shared
    ) -> Self {
        Self { provider, conversationID, attachmentID in
            guard provider.connectionType == .serverBacked else {
                throw AttachmentDownloadClientError.unsupportedProviderKind
            }
            guard let endpoint = ServerBackedEndpoint(rawValue: provider.baseURL),
                  let wsURL = endpoint.appendingRealtimePath(
                    "/api/v1/attachments/\(attachmentID.uuidString.lowercased())/download"
                  ),
                  var components = URLComponents(url: wsURL, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased()
            else {
                throw AttachmentDownloadClientError.invalidBaseURL(provider.baseURL)
            }

            switch scheme {
            case "wss":
                components.scheme = "https"
            case "ws":
                components.scheme = "http"
            default:
                throw AttachmentDownloadClientError.invalidBaseURL(provider.baseURL)
            }

            guard let downloadURL = components.url else {
                throw AttachmentDownloadClientError.invalidBaseURL(provider.baseURL)
            }

            var request = URLRequest(url: downloadURL)
            request.httpMethod = "GET"

            let resolvedAuth = try provider.authCredentials.resolved(using: keychain)
            if let header = resolvedAuth.authorizationHeader {
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }

            let (bytes, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AttachmentDownloadClientError.downloadRequestFailed(statusCode: -1)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AttachmentDownloadClientError.downloadRequestFailed(statusCode: http.statusCode)
            }

            let metadata = inferImageMetadata(from: bytes)
            let normalizedMimeType = normalizedMIMEType(
                preferred: contentTypeHeader(from: http),
                fallback: metadata.mimeType
            )
            let fileExtension = preferredExtension(
                mimeType: normalizedMimeType,
                fallback: metadata.fileExtension
            )
            let finalRelativePath = "images/\(attachmentID.uuidString.lowercased()).\(fileExtension)"

            guard let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: true) else {
                throw AttachmentDownloadClientError.attachmentStorageRootUnavailable
            }

            let existing = try await storageAttachments.snapshot(attachmentID)
            let finalURL = rootURL.appendingPathComponent(finalRelativePath, isDirectory: false)
            let tempURL = rootURL.appendingPathComponent(
                "tmp/\(attachmentID.uuidString.lowercased())-\(UUID().uuidString.lowercased()).part",
                isDirectory: false
            )

            do {
                try ensureParentDirectory(for: finalURL)
                try ensureParentDirectory(for: tempURL)
                try bytes.write(to: tempURL, options: .atomic)
                try promoteDownloadedFile(tempURL: tempURL, finalURL: finalURL)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw AttachmentDownloadClientError.writeFailed
            }

            let snapshot = AttachmentSnapshot(
                id: attachmentID,
                conversationId: conversationID,
                kind: .image,
                mimeType: normalizedMimeType,
                width: metadata.width,
                height: metadata.height,
                byteSize: Int64(bytes.count),
                sha256: sha256Hex(bytes),
                originalRelativePath: finalRelativePath,
                previewRelativePath: "",
                createdAt: existing?.createdAt ?? Date(),
                caption: existing?.caption ?? ""
            )
            try await storageAttachments.upsert(snapshot)

            if let existing, existing.originalRelativePath != finalRelativePath {
                let oldRelativePath = existing.originalRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                if oldRelativePath.isEmpty == false {
                    let oldURL = rootURL.appendingPathComponent(oldRelativePath, isDirectory: false)
                    if oldURL != finalURL {
                        try? FileManager.default.removeItem(at: oldURL)
                    }
                }
            }

            return attachmentID
        }
    }
}

private extension AttachmentDownloadClient {
    struct InferredImageMetadata: Sendable {
        var mimeType: String?
        var fileExtension: String?
        var width: Int
        var height: Int
    }

    static func contentTypeHeader(from response: HTTPURLResponse) -> String? {
        let value = response.value(forHTTPHeaderField: "Content-Type")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, value.isEmpty == false else { return nil }
        return value.split(separator: ";").first.map { String($0).lowercased() }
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
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0

        return InferredImageMetadata(
            mimeType: utType?.preferredMIMEType,
            fileExtension: utType?.preferredFilenameExtension,
            width: width,
            height: height
        )
    }

    static func normalizedMIMEType(preferred: String?, fallback: String?) -> String {
        let normalizedPreferred = preferred?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedPreferred, normalizedPreferred.isEmpty == false {
            return normalizedPreferred
        }

        let normalizedFallback = fallback?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedFallback, normalizedFallback.isEmpty == false {
            return normalizedFallback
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

    static func promoteDownloadedFile(tempURL: URL, finalURL: URL) throws {
        if FileManager.default.fileExists(atPath: finalURL.path) {
            _ = try FileManager.default.replaceItemAt(
                finalURL,
                withItemAt: tempURL,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
            return
        }
        try FileManager.default.moveItem(at: tempURL, to: finalURL)
    }

    static func sha256Hex(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
