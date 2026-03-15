import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct EncodedImagePayload: Equatable, Sendable {
    var id: UUID
    var mimeType: String
    var bytes: Data

    init(id: UUID, mimeType: String, bytes: Data) {
        self.id = id
        self.mimeType = mimeType
        self.bytes = bytes
    }
}

enum ImagePayloadEncodingMode: Equatable, Sendable {
    case preferSourceMimeWithJpegFallback(supportedMIMETypes: Set<String>)
    case alwaysJpeg
}

struct ImagePayloadEncodingConfig: Equatable, Sendable {
    var maxLongEdgePixels: Int
    var jpegCompressionQuality: Double
    var mode: ImagePayloadEncodingMode

    init(
        maxLongEdgePixels: Int = 1_280,
        jpegCompressionQuality: Double = 0.82,
        mode: ImagePayloadEncodingMode
    ) {
        self.maxLongEdgePixels = maxLongEdgePixels
        self.jpegCompressionQuality = jpegCompressionQuality
        self.mode = mode
    }
}

enum AttachmentPayloadEncodingError: AppErrorConvertible, Equatable, Sendable {
    case imageDecodeFailed(UUID)
    case imageNormalizeFailed(UUID)
    case imageEncodeFailed(UUID)

    var appError: AppError {
        let attachmentID: UUID
        let failure: String

        switch self {
        case let .imageDecodeFailed(id):
            attachmentID = id
            failure = "decode_failed"
        case let .imageNormalizeFailed(id):
            attachmentID = id
            failure = "normalize_failed"
        case let .imageEncodeFailed(id):
            attachmentID = id
            failure = "encode_failed"
        }

        return AppError(
            code: .attachment(.corruptImageInput),
            context: nil,
            details: AppErrorDetails([
                "image_input_failure": failure,
                "attachment_id": attachmentID.uuidString
            ]),
            underlying: nil
        )
    }
}

extension ImagePayloadEncodingConfig {
    static let openAICompatible = Self(
        mode: .preferSourceMimeWithJpegFallback(
            supportedMIMETypes: [
                "image/jpeg",
                "image/png",
                "image/webp",
                "image/gif"
            ]
        )
    )

    static let anthropic = Self(
        mode: .preferSourceMimeWithJpegFallback(
            supportedMIMETypes: [
                "image/jpeg",
                "image/png",
                "image/webp",
                "image/gif"
            ]
        )
    )

    static let ollama = Self(mode: .alwaysJpeg)
}

extension AttachmentPayloadEncoders {
    func encodeImagePayloads(
        _ binaries: [ResolvedAttachmentBinary],
        config: ImagePayloadEncodingConfig
    ) throws -> [EncodedImagePayload] {
        guard canEncode(.image) else { return [] }

        var encoded: [EncodedImagePayload] = []
        encoded.reserveCapacity(binaries.count)

        for binary in binaries where binary.kind == .image {
            let sourceMimeType = canonicalMIMEType(binary.mimeType)
            if shouldPassThroughSourceBytes(sourceMimeType: sourceMimeType, mode: config.mode) {
                encoded.append(
                    EncodedImagePayload(id: binary.id, mimeType: sourceMimeType, bytes: binary.bytes)
                )
                continue
            }

            let outputMimeType = preferredOutputMimeType(
                sourceMimeType: sourceMimeType,
                mode: config.mode
            )

            guard let decoded = decodeOrientedImage(
                data: binary.bytes,
                maxLongEdgePixels: config.maxLongEdgePixels
            ) else {
                throw AttachmentPayloadEncodingError.imageDecodeFailed(binary.id)
            }
            guard let normalized = normalizeSRGBImage(decoded) else {
                throw AttachmentPayloadEncodingError.imageNormalizeFailed(binary.id)
            }

            if let encodedBytes = encode(
                image: normalized,
                mimeType: outputMimeType,
                jpegCompressionQuality: config.jpegCompressionQuality
            ) {
                encoded.append(
                    EncodedImagePayload(id: binary.id, mimeType: outputMimeType, bytes: encodedBytes)
                )
                continue
            }

            let fallbackMimeType = "image/jpeg"
            guard let fallbackBytes = encode(
                image: normalized,
                mimeType: fallbackMimeType,
                jpegCompressionQuality: config.jpegCompressionQuality
            ) else {
                throw AttachmentPayloadEncodingError.imageEncodeFailed(binary.id)
            }
            encoded.append(
                EncodedImagePayload(id: binary.id, mimeType: fallbackMimeType, bytes: fallbackBytes)
            )
        }

        return encoded
    }

    private func preferredOutputMimeType(
        sourceMimeType: String,
        mode: ImagePayloadEncodingMode
    ) -> String {
        switch mode {
        case .alwaysJpeg:
            return "image/jpeg"
        case let .preferSourceMimeWithJpegFallback(supportedMIMETypes):
            return supportedMIMETypes.contains(sourceMimeType) ? sourceMimeType : "image/jpeg"
        }
    }

    private func shouldPassThroughSourceBytes(
        sourceMimeType: String,
        mode: ImagePayloadEncodingMode
    ) -> Bool {
        switch mode {
        case .alwaysJpeg:
            return false
        case let .preferSourceMimeWithJpegFallback(supportedMIMETypes):
            return supportedMIMETypes.contains(sourceMimeType)
        }
    }

    private func canonicalMIMEType(_ mimeType: String) -> String {
        let lowered = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "image/jpg" {
            return "image/jpeg"
        }
        return lowered
    }

    private func decodeOrientedImage(
        data: Data,
        maxLongEdgePixels: Int
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxLongEdgePixels)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func normalizeSRGBImage(_ image: CGImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bitmapInfo = image.hasAlphaChannel
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(
                x: 0,
                y: 0,
                width: CGFloat(image.width),
                height: CGFloat(image.height)
            )
        )
        return context.makeImage()
    }

    private func encode(
        image: CGImage,
        mimeType: String,
        jpegCompressionQuality: Double
    ) -> Data? {
        guard let type = utType(for: mimeType) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if mimeType == "image/jpeg" {
            properties[kCGImageDestinationLossyCompressionQuality] = jpegCompressionQuality
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private func utType(for mimeType: String) -> UTType? {
        switch mimeType {
        case "image/jpeg":
            return .jpeg
        case "image/png":
            return .png
        case "image/gif":
            return .gif
        case "image/webp":
            return .webP
        default:
            return UTType(mimeType: mimeType)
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
