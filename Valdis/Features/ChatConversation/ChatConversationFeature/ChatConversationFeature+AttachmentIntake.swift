import ComposableArchitecture
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ChatConversationFeature {
    func intakeImageDataEffect(
        _ items: [State.IntakeImageData],
        source: IntakeReport.Source,
        initialOrderIndex: Int,
        draftKey: DraftKey,
        initialSkippedCount: Int = 0
    ) -> Effect<Action> {
        guard items.isEmpty == false else { return .none }
        return .run { [date, draftKey, initialSkippedCount, items, source, storageClient, uuid] send in
            let report = await Self.ingestImageData(
                items,
                source: source,
                initialOrderIndex: initialOrderIndex,
                draftKey: draftKey,
                initialSkippedCount: initialSkippedCount,
                now: date(),
                makeID: { uuid.next() },
                storageClient: storageClient
            )
            await send(._intakeCompleted(report))
        }
    }

    func intakeFileURLEffect(
        _ urls: [URL],
        initialOrderIndex: Int,
        draftKey: DraftKey
    ) -> Effect<Action> {
        guard urls.isEmpty == false else { return .none }
        return .run { [date, draftKey, storageClient, urls, uuid] send in
            let report = await Self.ingestFileURLs(
                urls,
                initialOrderIndex: initialOrderIndex,
                draftKey: draftKey,
                now: date(),
                makeID: { uuid.next() },
                storageClient: storageClient
            )
            await send(._intakeCompleted(report))
        }
    }

    func intakeSkippedMessage(for report: IntakeReport) -> String {
        switch report.source {
        case .fileImporter:
            return report.added.isEmpty
                ? "No valid images were selected. Only image files are supported."
                : "Some files were skipped. Only image files are supported."
        case .gallery:
            return report.added.isEmpty
                ? "No valid photos were selected."
                : "Some selected photos were skipped because they could not be processed."
        case .camera:
            return "Captured photo could not be processed."
        }
    }

    func cleanupDraftAttachmentsEffect(ids: [UUID]) -> Effect<Action> {
        guard ids.isEmpty == false else { return .none }
        return .run { [ids, storageClient] _ in
            await Self.cleanupDraftAttachments(ids: ids, storageClient: storageClient)
        }
    }
}

private extension ChatConversationFeature {
    enum AttachmentIngestConstants {
        static let rootDirectoryName = "Attachments"
        static let jpegCompressionQuality = 0.82
    }

    static func ingestImageData(
        _ items: [State.IntakeImageData],
        source: IntakeReport.Source,
        initialOrderIndex: Int,
        draftKey: DraftKey,
        initialSkippedCount: Int = 0,
        now: Date,
        makeID: () -> UUID,
        storageClient: StorageClient
    ) async -> IntakeReport {
        guard let rootURL = ensureAttachmentsRootURL() else {
            return IntakeReport(
                source: source,
                added: [],
                skippedCount: items.count + initialSkippedCount,
                draftKey: draftKey
            )
        }

        var added: [State.DraftAttachmentRef] = []
        var skippedCount = initialSkippedCount

        for item in items {
            let orderIndex = initialOrderIndex + added.count
            let id = makeID()
            do {
                let artifact = try processImageData(
                    item.data,
                    id: id,
                    createdAt: now,
                    orderIndex: orderIndex,
                    rootURL: rootURL
                )

                do {
                    try await storageClient.draftAttachments.upsert(artifact.snapshot)
                    added.append(.init(id: artifact.snapshot.id))
                } catch {
                    try? FileManager.default.removeItem(at: artifact.absoluteURL)
                    skippedCount += 1
                }
            } catch {
                skippedCount += 1
            }
        }

        return IntakeReport(
            source: source,
            added: added,
            skippedCount: skippedCount,
            draftKey: draftKey
        )
    }

    static func cleanupDraftAttachments(
        ids: [UUID],
        storageClient: StorageClient
    ) async {
        guard ids.isEmpty == false else { return }
        do {
            let snapshots = try await storageClient.draftAttachments.snapshots(ids)
            try await storageClient.draftAttachments.deleteMany(ids)
            for snapshot in snapshots {
                removeAttachmentFiles(for: snapshot)
            }
        } catch {
            // Ignore cleanup failures; orphan sweeper/next cleanup pass can recover.
        }
    }

    static func ingestFileURLs(
        _ urls: [URL],
        initialOrderIndex: Int,
        draftKey: DraftKey,
        now: Date,
        makeID: () -> UUID,
        storageClient: StorageClient
    ) async -> IntakeReport {
        var items: [State.IntakeImageData] = []
        var skippedCount = 0
        items.reserveCapacity(urls.count)

        for url in urls {
            if let data = loadScopedData(from: url) {
                items.append(.init(data: data))
            } else {
                skippedCount += 1
            }
        }

        let result = await ingestImageData(
            items,
            source: .fileImporter,
            initialOrderIndex: initialOrderIndex,
            draftKey: draftKey,
            now: now,
            makeID: makeID,
            storageClient: storageClient
        )

        return IntakeReport(
            source: result.source,
            added: result.added,
            skippedCount: result.skippedCount + skippedCount,
            draftKey: result.draftKey
        )
    }

    static func ensureAttachmentsRootURL() -> URL? {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }

        let rootURL = appSupport.appendingPathComponent(
            AttachmentIngestConstants.rootDirectoryName,
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true
            )
            return rootURL
        } catch {
            return nil
        }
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

    static func removeAttachmentFiles(for snapshot: DraftAttachmentSnapshot) {
        guard let rootURL = ensureAttachmentsRootURL() else { return }
        removeAttachmentFile(relativePath: snapshot.originalRelativePath, rootURL: rootURL)
        removeAttachmentFile(relativePath: snapshot.previewRelativePath, rootURL: rootURL)
    }

    static func removeAttachmentFile(relativePath: String, rootURL: URL) {
        guard relativePath.isEmpty == false else { return }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try? FileManager.default.removeItem(at: fileURL)
    }

    struct ProcessedDraftAttachment {
        let snapshot: DraftAttachmentSnapshot
        let absoluteURL: URL
    }

    static func processImageData(
        _ data: Data,
        id: UUID,
        createdAt: Date,
        orderIndex: Int,
        rootURL: URL
    ) throws -> ProcessedDraftAttachment {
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

        let snapshot = DraftAttachmentSnapshot(
            id: id,
            kind: .image,
            mimeType: mimeType,
            width: cgImage.width,
            height: cgImage.height,
            byteSize: Int64(encoded.count),
            sha256: sha256(encoded),
            originalRelativePath: relativePath,
            previewRelativePath: "",
            createdAt: createdAt,
            orderIndex: orderIndex,
            caption: ""
        )

        return ProcessedDraftAttachment(snapshot: snapshot, absoluteURL: absoluteURL)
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
