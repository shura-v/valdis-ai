import CryptoKit
import Foundation
import ImageIO
import Logging
import UniformTypeIdentifiers
import Vapor

extension RealtimeRoutes {
    struct AttachmentUploadMultipartForm: Content {
        var conversation_id: UUID
        var attachment_id: UUID
        var file: File
    }

    struct DownloadedAttachmentPayload: Sendable {
        var bytes: Data
        var mimeType: String
    }

    struct InferredImageMetadata: Sendable {
        var mimeType: String?
        var fileExtension: String?
        var width: Int
        var height: Int
    }

    func handleAttachmentUpload(_ request: Request) async throws -> AttachmentUploadAckPayload {
        let payload = try request.content.decode(AttachmentUploadMultipartForm.self)
        let attachmentID = payload.attachment_id
        guard let bytes = payload.file.data.getData(
            at: payload.file.data.readerIndex,
            length: payload.file.data.readableBytes
        ) else {
            throw Abort(.badRequest, reason: "Attachment payload is empty.")
        }
        return try await ingestAttachmentUpload(
            conversationID: payload.conversation_id,
            attachmentID: attachmentID,
            bytes: bytes,
            providedMimeType: payload.file.contentType?.description
        )
    }

    func handleAttachmentDownload(_ request: Request) async throws -> Response {
        guard let attachmentID = request.parameters.get("attachment_id", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid attachment id.")
        }
        let payload = try await downloadAttachmentPayload(attachmentID: attachmentID)
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: payload.mimeType)
        headers.replaceOrAdd(name: "x-attachment-id", value: attachmentID.uuidString.lowercased())
        return Response(
            status: .ok,
            headers: headers,
            body: .init(data: payload.bytes)
        )
    }

    func downloadAttachmentPayload(attachmentID: UUID) async throws -> DownloadedAttachmentPayload {
        guard let snapshot = try await storage.attachments.snapshot(attachmentID) else {
            throw Abort(.notFound, reason: "Attachment is missing.")
        }
        let relativePath = snapshot.originalRelativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard relativePath.isEmpty == false else {
            throw Abort(.notFound, reason: "Attachment file path is missing.")
        }
        guard let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false) else {
            throw Abort(.internalServerError, reason: "Attachments root is unavailable.")
        }

        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw Abort(.notFound, reason: "Attachment file not found.")
        }

        let bytes = try Data(contentsOf: fileURL)
        let mimeType = normalizedMIMEType(preferred: snapshot.mimeType, fallback: nil)
        return DownloadedAttachmentPayload(bytes: bytes, mimeType: mimeType)
    }

    func ingestAttachmentUpload(
        conversationID: UUID,
        attachmentID: UUID,
        bytes: Data,
        providedMimeType: String?
    ) async throws -> AttachmentUploadAckPayload {
        let existing = try await storage.attachments.snapshot(attachmentID)
        if let existing,
           existing.conversationId != IdGenerator.null,
           existing.conversationId != conversationID {
            throw Abort(
                .conflict,
                reason: "Attachment belongs to another conversation."
            )
        }
        let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: true)
        guard let rootURL else {
            throw Abort(.internalServerError, reason: "Attachments root is unavailable.")
        }

        let inferred = inferImageMetadata(from: bytes)
        let normalizedMime = normalizedMIMEType(
            preferred: providedMimeType,
            fallback: inferred.mimeType
        )
        let fileExtension = preferredExtension(
            mimeType: normalizedMime,
            fallback: inferred.fileExtension
        )

        let finalRelativePath = "images/\(attachmentID.uuidString.lowercased()).\(fileExtension)"
        let tempRelativePath = "tmp/\(attachmentID.uuidString.lowercased())-\(UUID().uuidString.lowercased()).part"
        let finalURL = rootURL.appendingPathComponent(finalRelativePath, isDirectory: false)
        let tempURL = rootURL.appendingPathComponent(tempRelativePath, isDirectory: false)
        try ensureParentDirectory(for: tempURL)
        try ensureParentDirectory(for: finalURL)
        try bytes.write(to: tempURL, options: .atomic)
        do {
            try promoteUploadedFile(tempURL: tempURL, finalURL: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        let snapshot = AttachmentSnapshot(
            id: attachmentID,
            conversationId: conversationID,
            kind: .image,
            mimeType: normalizedMime,
            width: inferred.width,
            height: inferred.height,
            byteSize: Int64(bytes.count),
            sha256: sha256Hex(bytes),
            originalRelativePath: finalRelativePath,
            previewRelativePath: "",
            createdAt: existing?.createdAt ?? Date(),
            caption: existing?.caption ?? ""
        )
        try await storage.attachments.upsert(snapshot)

        if let existing, existing.originalRelativePath != finalRelativePath {
            let oldRelativePath = existing.originalRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if oldRelativePath.isEmpty == false {
                let oldURL = rootURL.appendingPathComponent(oldRelativePath, isDirectory: false)
                if oldURL != finalURL {
                    try? FileManager.default.removeItem(at: oldURL)
                }
            }
        }

        logger.info(
            "Attachment upload ingested",
            metadata: [
                "attachmentId": .string(attachmentID.uuidString),
                "byteSize": .stringConvertible(bytes.count),
                "mimeType": .string(normalizedMime)
            ]
        )

        return AttachmentUploadAckPayload(attachment_id: attachmentID)
    }

    internal func handleAttachmentSyncPreflightRequest(
        _ event: AttachmentSyncPreflightRequestEvent,
        ws: WebSocket
    ) async throws {
        let conversationId = event.conversation_id
        do {
            let serverSliceAttachmentIDs = try await serverAttachmentIDsAfterCursor(
                conversationID: conversationId,
                cursor: event.cursor
            )
            let candidateIDs = deduplicatedAttachmentIDs(event.candidate_attachment_ids)
            let candidateSet = Set(candidateIDs)

            let existingSnapshots = try await storage.attachments.snapshots(ids: candidateIDs)
            let attachmentsRootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false)
            let existingIDSet = Set(
                existingSnapshots.compactMap { snapshot in
                    snapshot.conversationId == conversationId
                        && attachmentBinaryExists(snapshot: snapshot, rootURL: attachmentsRootURL)
                        ? snapshot.id
                        : nil
                }
            )

            let uploadIDs = candidateIDs.filter { existingIDSet.contains($0) == false }
            let downloadIDs = serverSliceAttachmentIDs.filter { candidateSet.contains($0) == false }

            let response = AttachmentSyncPreflightResponseEvent(
                request_id: event.request_id,
                conversation_id: conversationId,
                upload_attachment_ids: uploadIDs,
                download_attachment_ids: downloadIDs
            )
            try await ws.emit(
                response,
                logger: logger,
                metadata: [
                    "requestId": .string(event.request_id.uuidString),
                    "conversationId": .string(conversationId.uuidString),
                    "candidateCount": .stringConvertible(candidateIDs.count),
                    "uploadCount": .stringConvertible(uploadIDs.count),
                    "downloadCount": .stringConvertible(downloadIDs.count)
                ]
            )
        } catch {
            logger.error(
                "Failed attachment sync preflight",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "requestId": .string(event.request_id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            let payload = RealtimeErrorPayload.from(
                appError: AppError(code: .attachment(.syncPreflightFailed)),
                fallbackDetails: [
                    "conversation_id": conversationId.uuidString,
                    "type": RealtimeEventType.attachmentSyncPreflightRequest.rawValue,
                    "request_id": event.request_id.uuidString,
                    "error": String(describing: error)
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: nil,
                conversationId: conversationId,
                requestId: event.request_id.uuidString,
                details: payload.details
            )
        }
    }

    internal func serverAttachmentIDsAfterCursor(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> [UUID] {
        let snapshots = try await storage.messages.historySnapshots(conversationId: conversationID)
        var ordered: [UUID] = []
        var seen: Set<UUID> = []

        for snapshot in snapshots {
            let messageCursor = HistorySyncCursor(
                lastUpdatedAt: snapshot.updatedAt,
                lastMessageID: snapshot.id
            )
            guard messageCursor.isLexicographicallyAfter(cursor) else { continue }
            guard snapshot.isDeleted == false else { continue }
            for attachmentID in snapshot.attachmentIDs {
                guard seen.insert(attachmentID).inserted else { continue }
                ordered.append(attachmentID)
            }
        }

        return ordered
    }

    internal func deduplicatedAttachmentIDs(_ ids: [UUID]) -> [UUID] {
        var ordered: [UUID] = []
        ordered.reserveCapacity(ids.count)
        var seen: Set<UUID> = []
        for id in ids {
            guard seen.insert(id).inserted else { continue }
            ordered.append(id)
        }
        return ordered
    }

    func inferImageMetadata(from bytes: Data) -> InferredImageMetadata {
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

    func normalizedMIMEType(preferred: String?, fallback: String?) -> String {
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

    func preferredExtension(mimeType: String, fallback: String?) -> String {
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

    func attachmentBinaryExists(snapshot: AttachmentSnapshot, rootURL: URL?) -> Bool {
        guard let rootURL else { return false }
        let relativePath = snapshot.originalRelativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard relativePath.isEmpty == false else { return false }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        return FileManager.default.fileExists(atPath: fileURL.path)
            && FileManager.default.isReadableFile(atPath: fileURL.path)
    }

    func ensureParentDirectory(for fileURL: URL) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
    }

    func promoteUploadedFile(tempURL: URL, finalURL: URL) throws {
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

    func sha256Hex(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
