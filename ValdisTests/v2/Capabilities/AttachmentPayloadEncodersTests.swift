import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Valdis

final class AttachmentPayloadEncodersTests: XCTestCase {
    func testAlwaysJpegEncodingResizesToLongEdge1280() throws {
        let sourceData = try makeImageData(width: 2_000, height: 1_000, type: .png)
        let attachmentID = UUID()
        let binary = ResolvedAttachmentBinary(
            id: attachmentID,
            kind: .image,
            mimeType: "image/png",
            fileURL: URL(fileURLWithPath: "/tmp/input.png"),
            bytes: sourceData
        )

        let encoded = try AttachmentPayloadEncoders.localLlmDefaults.encodeImagePayloads(
            [binary],
            config: .ollama
        )

        XCTAssertEqual(encoded.count, 1)
        XCTAssertEqual(encoded[0].mimeType, "image/jpeg")
        let dimensions = imageDimensions(from: encoded[0].bytes)
        XCTAssertEqual(dimensions?.width, 1_280)
        XCTAssertEqual(dimensions?.height, 640)
    }

    func testPreferSourceMimeWhenSupported() throws {
        let sourceData = try makeImageData(width: 800, height: 600, type: .png)
        let attachmentID = UUID()
        let binary = ResolvedAttachmentBinary(
            id: attachmentID,
            kind: .image,
            mimeType: "image/png",
            fileURL: URL(fileURLWithPath: "/tmp/input.png"),
            bytes: sourceData
        )

        let encoded = try AttachmentPayloadEncoders.localLlmDefaults.encodeImagePayloads(
            [binary],
            config: .openAICompatible
        )

        XCTAssertEqual(encoded.count, 1)
        XCTAssertEqual(encoded[0].mimeType, "image/png")
        XCTAssertEqual(encoded[0].bytes, sourceData)
    }

    func testFallsBackToJpegForUnsupportedSourceMime() throws {
        let sourceData = try makeImageData(width: 800, height: 600, type: .png)
        let attachmentID = UUID()
        let binary = ResolvedAttachmentBinary(
            id: attachmentID,
            kind: .image,
            mimeType: "image/heic",
            fileURL: URL(fileURLWithPath: "/tmp/input.heic"),
            bytes: sourceData
        )

        let encoded = try AttachmentPayloadEncoders.localLlmDefaults.encodeImagePayloads(
            [binary],
            config: .anthropic
        )

        XCTAssertEqual(encoded.count, 1)
        XCTAssertEqual(encoded[0].mimeType, "image/jpeg")
    }
}

private extension AttachmentPayloadEncodersTests {
    func makeImageData(width: Int, height: Int, type: UTType) throws -> Data {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let cgImage = context.makeImage() else {
            throw TestError.failedToCreateImage
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil
        ) else {
            throw TestError.failedToCreateDestination
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw TestError.failedToFinalizeImage
        }
        return data as Data
    }

    func imageDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (width: image.width, height: image.height)
    }
}

private enum TestError: Error {
    case failedToCreateImage
    case failedToCreateDestination
    case failedToFinalizeImage
}
