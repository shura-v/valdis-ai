import XCTest
@testable import Valdis

final class LlmCapabilityAppErrorMapperTests: XCTestCase {
    func testAttachmentNotFoundMapsToMissingImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentBinaryResolverError.attachmentNotFound(attachmentID)

        let appError = LlmCapabilityAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.missingImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "attachment_not_found")
    }

    func testUnreadableFileMapsToUnreadableImageInputAppError() {
        let attachmentID = UUID()
        let fileURL = URL(fileURLWithPath: "/tmp/image.jpg")
        let error = AttachmentBinaryResolverError.unreadableFile(id: attachmentID, fileURL: fileURL)

        let appError = LlmCapabilityAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.unreadableImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["file_url"], fileURL.path)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "unreadable_file")
    }

    func testDecodeFailureMapsToCorruptImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentPayloadEncodingError.imageDecodeFailed(attachmentID)

        let appError = LlmCapabilityAppErrorMapper.appError(from: error)

        XCTAssertEqual(appError?.code, .attachment(.corruptImageInput))
        XCTAssertEqual(appError?.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError?.details?.entries["image_input_failure"], "decode_failed")
    }

    func testRealtimePayloadIncludesStableCodeAndMergedDetails() {
        let attachmentID = UUID()
        let sourceError = AttachmentPayloadEncodingError.imageEncodeFailed(attachmentID)

        let payload = LlmCapabilityAppErrorMapper.realtimePayload(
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

    func testProviderToolCallParseErrorPreservesAppErrorMetadata() {
        let error = ProviderToolCallParseError(
            appError: AppError(
                code: .unknown,
                context: nil,
                details: AppErrorDetails([
                    "provider": "openai_compatible",
                    "tool_name": NearbyPlacesTool.name,
                    "tool_call_id": "call_123"
                ]),
                underlying: AppErrorUnderlying(
                    domain: "NSCocoaErrorDomain",
                    code: 3840,
                    description: "Malformed JSON"
                )
            )
        )

        let payload = LlmCapabilityAppErrorMapper.realtimePayload(
            for: error,
            fallbackDetails: [
                "providerKind": ProviderKind.openAICompatible.rawValue
            ]
        )

        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.unknown.stableCode)
        XCTAssertEqual(payload.details["provider"], "openai_compatible")
        XCTAssertEqual(payload.details["tool_name"], NearbyPlacesTool.name)
        XCTAssertEqual(payload.details["tool_call_id"], "call_123")
    }

    func testRawAppErrorPreservesStableCodeAndToolMetadata() {
        let error = AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: .realtimeWebSocket,
            details: AppErrorDetails([
                "tool_name": NearbyPlacesTool.name,
                "tool_call_id": "call_987",
                "reason": "missing_query"
            ]),
            underlying: nil
        )

        let payload = LlmCapabilityAppErrorMapper.realtimePayload(
            for: error,
            fallbackDetails: [
                "providerKind": ProviderKind.apple.rawValue
            ]
        )

        XCTAssertEqual(payload.message, error.userFacingMessage)
        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.inference(.toolExecutionInvalidInput).stableCode)
        XCTAssertEqual(payload.details["app_error_context"], AppErrorContext.realtimeWebSocket.rawValue)
        XCTAssertEqual(payload.details["tool_name"], NearbyPlacesTool.name)
        XCTAssertEqual(payload.details["tool_call_id"], "call_987")
        XCTAssertEqual(payload.details["reason"], "missing_query")
        XCTAssertEqual(payload.details["providerKind"], ProviderKind.apple.rawValue)
    }
}
