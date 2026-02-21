import XCTest
@testable import Valdis

final class LlmImageInputAppErrorMapperTests: XCTestCase {
    func testAttachmentNotFoundMapsToMissingImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentBinaryResolverError.attachmentNotFound(attachmentID)

        let appError = LlmImageInputAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.missingImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "attachment_not_found")
    }

    func testUnreadableFileMapsToUnreadableImageInputAppError() {
        let attachmentID = UUID()
        let fileURL = URL(fileURLWithPath: "/tmp/image.jpg")
        let error = AttachmentBinaryResolverError.unreadableFile(id: attachmentID, fileURL: fileURL)

        let appError = LlmImageInputAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.unreadableImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["file_url"], fileURL.path)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "unreadable_file")
    }

    func testDecodeFailureMapsToCorruptImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentPayloadEncodingError.imageDecodeFailed(attachmentID)

        let appError = LlmImageInputAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.corruptImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "decode_failed")
    }

    func testRealtimePayloadIncludesStableCodeAndMergedDetails() {
        let attachmentID = UUID()
        let sourceError = AttachmentPayloadEncodingError.imageEncodeFailed(attachmentID)

        let payload = LlmImageInputAppErrorMapper.realtimePayload(
            for: sourceError,
            fallbackDetails: [
                "providerKind": ProviderKind.ollama.rawValue,
                "connectionType": ConnectionType.http.rawValue
            ]
        )

        XCTAssertEqual(payload.message, "Some attached images are corrupted or unsupported. Use different images and try again.")
        XCTAssertEqual(payload.details["app_error_code"], "attachment.corruptImageInput")
        XCTAssertEqual(payload.details["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(payload.details["image_input_failure"], "encode_failed")
        XCTAssertEqual(payload.details["providerKind"], ProviderKind.ollama.rawValue)
        XCTAssertEqual(payload.details["connectionType"], ConnectionType.http.rawValue)
    }
}
