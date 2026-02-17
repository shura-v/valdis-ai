import ComposableArchitecture
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ChatRootFeature {
    func intakeImageDataEffect(
        jobId: UUID,
        _ items: [Data],
        source: AttachmentIntakeReport.Source,
        draftKey: ChatDraftKey,
        initialSkippedCount: Int = 0
    ) -> Effect<Action> {
        guard items.isEmpty == false else { return .none }
        return .run { [
            date,
            initialSkippedCount,
            items,
            jobId,
            source,
            storageClient,
            uuid
        ] send in
            let report = await Self.ingestImageData(
                items,
                source: source,
                jobId: jobId,
                messageId: Self.messageId(for: draftKey),
                initialSkippedCount: initialSkippedCount,
                now: date(),
                makeID: { uuid.next() },
                storageClient: storageClient
            )
            await send(._attachmentIntakeCompleted(report))
        }
    }

    func intakeFileURLEffect(
        jobId: UUID,
        _ urls: [URL],
        draftKey: ChatDraftKey
    ) -> Effect<Action> {
        guard urls.isEmpty == false else { return .none }
        return .run { [date, jobId, storageClient, urls, uuid] send in
            let report = await Self.ingestFileURLs(
                urls,
                jobId: jobId,
                messageId: Self.messageId(for: draftKey),
                now: date(),
                makeID: { uuid.next() },
                storageClient: storageClient
            )
            await send(._attachmentIntakeCompleted(report))
        }
    }

    func attachmentIntakeSkippedMessage(
        source: AttachmentIntakeReport.Source,
        hasAdded: Bool
    ) -> String {
        switch source {
        case .fileImporter:
            return hasAdded
                ? "Some files were skipped. Only image files are supported."
                : "No valid images were selected. Only image files are supported."
        case .gallery:
            return hasAdded
                ? "Some selected photos were skipped because they could not be processed."
                : "No valid photos were selected."
        case .camera:
            return "Captured photo could not be processed."
        }
    }
}

private extension ChatRootFeature {
    enum AttachmentIngestConstants {
        static let jpegCompressionQuality = 0.82
    }

    static func ingestImageData(
        _ items: [Data],
        source: AttachmentIntakeReport.Source,
        jobId: UUID,
        messageId: UUID,
        initialSkippedCount: Int = 0,
        now: Date,
        makeID: () -> UUID,
        storageClient: StorageClient
    ) async -> AttachmentIntakeReport {
        guard let rootURL = ensureAttachmentsRootURL() else {
            return AttachmentIntakeReport(
                source: source,
                added: [],
                skippedCount: items.count + initialSkippedCount,
                jobId: jobId
            )
        }

        var added: [AttachmentRef] = []
        var skippedCount = initialSkippedCount

        for item in items {
            let id = makeID()
            do {
                let artifact = try processImageData(
                    item,
                    id: id,
                    messageId: messageId,
                    createdAt: now,
                    rootURL: rootURL
                )

                do {
                    try await storageClient.attachments.upsert(artifact.snapshot)
                    added.append(.init(id: artifact.snapshot.id))
                } catch {
                    try? FileManager.default.removeItem(at: artifact.absoluteURL)
                    skippedCount += 1
                }
            } catch {
                skippedCount += 1
            }
        }

        return AttachmentIntakeReport(
            source: source,
            added: added,
            skippedCount: skippedCount,
            jobId: jobId
        )
    }

    static func ingestFileURLs(
        _ urls: [URL],
        jobId: UUID,
        messageId: UUID,
        now: Date,
        makeID: () -> UUID,
        storageClient: StorageClient
    ) async -> AttachmentIntakeReport {
        var items: [Data] = []
        var skippedCount = 0
        items.reserveCapacity(urls.count)

        for url in urls {
            if let data = loadScopedData(from: url) {
                items.append(data)
            } else {
                skippedCount += 1
            }
        }

        let result = await ingestImageData(
            items,
            source: .fileImporter,
            jobId: jobId,
            messageId: messageId,
            now: now,
            makeID: makeID,
            storageClient: storageClient
        )

        return AttachmentIntakeReport(
            source: result.source,
            added: result.added,
            skippedCount: result.skippedCount + skippedCount,
            jobId: result.jobId
        )
    }

    static func ensureAttachmentsRootURL() -> URL? {
        AttachmentFileCleanup.attachmentsRootURL(createIfMissing: true)
    }

    static func loadScopedData(from url: URL) -> Data? {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try? Data(contentsOf: url)
    }

    struct ProcessedAttachment {
        let snapshot: AttachmentSnapshot
        let absoluteURL: URL
    }

    static func processImageData(
        _ data: Data,
        id: UUID,
        messageId: UUID,
        createdAt: Date,
        rootURL: URL
    ) throws -> ProcessedAttachment {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AttachmentIngestError.decodeFailed
        }

        let hasAlpha = cgImage.hasAlphaChannel
        let outputType: UTType = hasAlpha ? .png : .jpeg
        let fileExtension = hasAlpha ? "png" : "jpg"
        let mimeType = hasAlpha ? "image/png" : "image/jpeg"

        guard let encoded = encodeImage(
            cgImage,
            as: outputType,
            jpegQuality: AttachmentIngestConstants.jpegCompressionQuality
        ) else {
            throw AttachmentIngestError.encodeFailed
        }

        let relativePath = "\(id.uuidString.lowercased()).\(fileExtension)"
        let absoluteURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try encoded.write(to: absoluteURL, options: .atomic)

        let snapshot = AttachmentSnapshot(
            id: id,
            kind: .image,
            owner: .init(messageId: messageId),
            mimeType: mimeType,
            width: cgImage.width,
            height: cgImage.height,
            byteSize: Int64(encoded.count),
            sha256: sha256(encoded),
            originalRelativePath: relativePath,
            previewRelativePath: "",
            createdAt: createdAt,
            caption: ""
        )

        return ProcessedAttachment(snapshot: snapshot, absoluteURL: absoluteURL)
    }

    static func encodeImage(_ image: CGImage, as type: UTType, jpegQuality: Double) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var properties: [CFString: Any] = [:]
        if type == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    static func sha256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func messageId(for draftKey: ChatDraftKey) -> UUID {
        switch draftKey {
        case .existing:
            return IdGenerator.null
        case .newConversation:
            return IdGenerator.null
        }
    }
}

private extension CGImage {
    var hasAlphaChannel: Bool {
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        case .alphaOnly, .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
    }
}

private enum AttachmentIngestError: Error {
    case decodeFailed
    case encodeFailed
}
