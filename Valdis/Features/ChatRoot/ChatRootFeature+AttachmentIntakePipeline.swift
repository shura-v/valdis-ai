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
        conversationId: UUID?,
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
                conversationId: conversationId,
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
        conversationId: UUID?
    ) -> Effect<Action> {
        guard urls.isEmpty == false else { return .none }
        return .run { [date, jobId, storageClient, urls, uuid] send in
            let report = await Self.ingestFileURLs(
                urls,
                jobId: jobId,
                conversationId: conversationId,
                now: date(),
                makeID: { uuid.next() },
                storageClient: storageClient
            )
            await send(._attachmentIntakeCompleted(report))
        }
    }

}

private extension ChatRootFeature {
    enum AttachmentIngestConstants {
        static let imagesDirectoryName = "images"
        static let jpegCompressionQuality = 0.8
        static let maxLongEdgePixels: CGFloat = 2048
        static let maxMegapixels: CGFloat = 4
        static let maxAspectRatio: CGFloat = 8
    }

    static func ingestImageData(
        _ items: [Data],
        source: AttachmentIntakeReport.Source,
        jobId: UUID,
        conversationId: UUID?,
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
                    conversationId: conversationId ?? IdGenerator.null,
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
        conversationId: UUID?,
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
            conversationId: conversationId,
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
        conversationId: UUID,
        createdAt: Date,
        rootURL: URL
    ) throws -> ProcessedAttachment {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let sourceImage = decodeOrientedImage(source) else {
            throw AttachmentIngestError.decodeFailed
        }

        let normalizedImage = try normalizeImage(sourceImage)
        let kind: AttachmentKind = .image
        let hasAlpha = normalizedImage.hasAlphaChannel
        let outputType: UTType = hasAlpha ? .png : .jpeg
        let fileExtension = hasAlpha ? "png" : "jpg"
        let mimeType = outputType.preferredMIMEType ?? (hasAlpha ? "image/png" : "image/jpeg")

        guard let encoded = encodeImage(
            normalizedImage,
            as: outputType,
            jpegQuality: AttachmentIngestConstants.jpegCompressionQuality
        ) else {
            throw AttachmentIngestError.encodeFailed
        }

        let kindDirectoryName = directoryName(for: kind)
        let kindDirectoryURL = rootURL.appendingPathComponent(
            kindDirectoryName,
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: kindDirectoryURL,
            withIntermediateDirectories: true
        )

        let relativePath = "\(kindDirectoryName)/\(id.uuidString.lowercased()).\(fileExtension)"
        let absoluteURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try encoded.write(to: absoluteURL, options: .atomic)

        let snapshot = AttachmentSnapshot(
            id: id,
            conversationId: conversationId,
            kind: kind,
            mimeType: mimeType,
            width: normalizedImage.width,
            height: normalizedImage.height,
            byteSize: Int64(encoded.count),
            sha256: sha256(encoded),
            originalRelativePath: relativePath,
            previewRelativePath: "",
            createdAt: createdAt,
            caption: ""
        )

        return ProcessedAttachment(snapshot: snapshot, absoluteURL: absoluteURL)
    }

    static func directoryName(for kind: AttachmentKind) -> String {
        switch kind {
        case .image:
            return AttachmentIngestConstants.imagesDirectoryName
        }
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

    static func decodeOrientedImage(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: AttachmentIngestConstants.maxLongEdgePixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func normalizeImage(_ image: CGImage) throws -> CGImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0 else {
            throw AttachmentIngestError.invalidDimensions
        }

        let aspectRatio = max(width / height, height / width)
        guard aspectRatio <= AttachmentIngestConstants.maxAspectRatio else {
            throw AttachmentIngestError.aspectRatioExceeded
        }

        let maxDimension = max(width, height)
        let maxPixels = AttachmentIngestConstants.maxMegapixels * 1_000_000
        let currentPixels = width * height
        let longEdgeScale = min(1, AttachmentIngestConstants.maxLongEdgePixels / maxDimension)
        let megapixelScale = min(1, sqrt(maxPixels / currentPixels))
        let scale = min(longEdgeScale, megapixelScale)

        let targetWidth = max(1, Int((width * scale).rounded(.toNearestOrAwayFromZero)))
        let targetHeight = max(1, Int((height * scale).rounded(.toNearestOrAwayFromZero)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw AttachmentIngestError.normalizeFailed
        }

        let bitmapInfo = image.hasAlphaChannel
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw AttachmentIngestError.normalizeFailed
        }

        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(
                x: 0,
                y: 0,
                width: CGFloat(targetWidth),
                height: CGFloat(targetHeight)
            )
        )
        guard let output = context.makeImage() else {
            throw AttachmentIngestError.normalizeFailed
        }
        return output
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
    case invalidDimensions
    case aspectRatioExceeded
    case normalizeFailed
    case encodeFailed
}
