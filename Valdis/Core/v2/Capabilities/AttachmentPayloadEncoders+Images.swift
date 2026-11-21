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

extension AttachmentPayloadEncoders {
    func encodeImagePayloads(
        _ binaries: [ResolvedAttachmentBinary]
    ) throws -> [EncodedImagePayload] {
        guard canEncode(.image) else { return [] }

        var encoded: [EncodedImagePayload] = []
        encoded.reserveCapacity(binaries.count)

        for binary in binaries where binary.kind == .image {
            let sourceMimeType = canonicalMIMEType(binary.mimeType)
            if ["image/jpeg", "image/png", "image/webp", "image/gif"].contains(sourceMimeType) {
                encoded.append(
                    EncodedImagePayload(id: binary.id, mimeType: sourceMimeType, bytes: binary.bytes)
                )
                continue
            }

            guard let decoded = decodeOrientedImage(
                data: binary.bytes,
                maxLongEdgePixels: 1_280
            ) else {
                throw AttachmentPayloadEncodingError.imageDecodeFailed(binary.id)
            }
            guard let normalized = normalizeSRGBImage(decoded) else {
                throw AttachmentPayloadEncodingError.imageNormalizeFailed(binary.id)
            }

            guard let bytes = encodeJPEG(normalized) else {
                throw AttachmentPayloadEncodingError.imageEncodeFailed(binary.id)
            }
            encoded.append(EncodedImagePayload(id: binary.id, mimeType: "image/jpeg", bytes: bytes))
        }

        return encoded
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

    private func encodeJPEG(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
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
