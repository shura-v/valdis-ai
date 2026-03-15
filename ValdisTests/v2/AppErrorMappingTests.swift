import XCTest
@testable import Valdis

final class AppErrorMappingTests: XCTestCase {
    func testAttachmentNotFoundMapsToMissingImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentBinaryResolverError.attachmentNotFound(attachmentID)

        let appError = AppError.from(error)

        XCTAssertEqual(appError.code, .attachment(.missingImageInput))
        XCTAssertEqual(appError.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError.details?.entries["image_input_failure"], "attachment_not_found")
    }

    func testUnreadableFileMapsToUnreadableImageInputAppError() {
        let attachmentID = UUID()
        let fileURL = URL(fileURLWithPath: "/tmp/image.jpg")
        let error = AttachmentBinaryResolverError.unreadableFile(id: attachmentID, fileURL: fileURL)

        let appError = AppError.from(error)

        XCTAssertEqual(appError.code, .attachment(.unreadableImageInput))
        XCTAssertEqual(appError.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError.details?.entries["file_url"], fileURL.path)
        XCTAssertEqual(appError.details?.entries["image_input_failure"], "unreadable_file")
    }

    func testDecodeFailureMapsToCorruptImageInputAppError() {
        let attachmentID = UUID()
        let error = AttachmentPayloadEncodingError.imageDecodeFailed(attachmentID)

        let appError = AppError.from(error)

        XCTAssertEqual(appError.code, .attachment(.corruptImageInput))
        XCTAssertEqual(appError.details?.entries["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(appError.details?.entries["image_input_failure"], "decode_failed")
    }

    func testRealtimeErrorPayloadFromAppErrorIncludesStableCodeAndMergedDetails() throws {
        let attachmentID = UUID()
        let appError = AppError.from(AttachmentPayloadEncodingError.imageEncodeFailed(attachmentID))

        let payload = RealtimeErrorPayload.from(
            appError: appError,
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

    func testAppErrorFromPreservesProviderToolCallParseErrorMetadata() {
        let sourceError = ProviderToolCallParseError(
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
        let appError = AppError.from(sourceError)

        let payload = RealtimeErrorPayload.from(
            appError: appError,
            fallbackDetails: [
                "providerKind": ProviderKind.openAICompatible.rawValue
            ]
        )

        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.unknown.stableCode)
        XCTAssertEqual(payload.message, appError.userFacingMessage)
        XCTAssertEqual(payload.details["provider"], "openai_compatible")
        XCTAssertEqual(payload.details["tool_name"], NearbyPlacesTool.name)
        XCTAssertEqual(payload.details["tool_call_id"], "call_123")
        XCTAssertEqual(payload.details["underlying_domain"], "NSCocoaErrorDomain")
        XCTAssertEqual(payload.details["underlying_code"], "3840")
        XCTAssertEqual(payload.details["underlying_description"], "Malformed JSON")
    }

    func testRealtimeErrorPayloadFromRawAppErrorPreservesStableCodeAndToolMetadata() {
        let appError = AppError(
            code: .inference(.toolExecutionInvalidInput),
            context: .realtimeWebSocket,
            details: AppErrorDetails([
                "tool_name": NearbyPlacesTool.name,
                "tool_call_id": "call_987",
                "reason": "missing_query"
            ]),
            underlying: nil
        )

        let payload = RealtimeErrorPayload.from(
            appError: appError,
            fallbackDetails: [
                "providerKind": ProviderKind.apple.rawValue
            ]
        )

        XCTAssertEqual(payload.message, appError.userFacingMessage)
        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.inference(.toolExecutionInvalidInput).stableCode)
        XCTAssertEqual(payload.details["app_error_context"], AppErrorContext.realtimeWebSocket.rawValue)
        XCTAssertEqual(payload.details["tool_name"], NearbyPlacesTool.name)
        XCTAssertEqual(payload.details["tool_call_id"], "call_987")
        XCTAssertEqual(payload.details["reason"], "missing_query")
        XCTAssertEqual(payload.details["providerKind"], ProviderKind.apple.rawValue)
    }

    func testProviderCapabilityUnavailableMapsToTypedAvailabilityAppError() {
        let appError = AppError.from(ProviderError.capabilityUnavailable("provider missing"))

        XCTAssertEqual(appError.code, .provider(.capabilityUnavailable))
        XCTAssertEqual(appError.details?.entries["provider_error"], "capability_unavailable")
        XCTAssertEqual(appError.details?.entries["provider_reason"], "provider missing")
        XCTAssertEqual(appError.underlying?.description, "provider missing")
    }

    func testLlmOperationFailedMapsMissingApiKeyToTypedProviderError() {
        let appError = AppError.llmOperationFailed("Missing API key")

        XCTAssertEqual(appError.code, .provider(.apiKeyMissing))
        XCTAssertEqual(appError.details?.entries["provider_error"], "operation_failed")
        XCTAssertEqual(appError.details?.entries["provider_reason"], "Missing API key")
    }

    func testLlmOperationFailedMapsInvalidBaseURLToTypedProviderError() {
        let appError = AppError.llmOperationFailed("Invalid base URL")

        XCTAssertEqual(appError.code, .provider(.invalidBaseURL))
        XCTAssertEqual(appError.details?.entries["provider_reason"], "Invalid base URL")
    }

    func testLlmOperationFailedMapsInvalidResponseToTypedProviderError() {
        let appError = AppError.llmOperationFailed("Invalid response")

        XCTAssertEqual(appError.code, .provider(.invalidResponse))
    }

    func testLlmOperationFailedMapsEmptyModelListToTypedProviderError() {
        let appError = AppError.llmOperationFailed("Empty model list")

        XCTAssertEqual(appError.code, .provider(.emptyModelList))
    }

    func testLlmOperationFailedMapsEmptyAssistantContentToTypedProviderError() {
        let appError = AppError.llmOperationFailed("Assistant returned empty content. Try increasing Max Response Tokens in Settings.")

        XCTAssertEqual(appError.code, .provider(.emptyAssistantContent))
    }

    func testCancellationErrorMapsToCancelledAppError() {
        let appError = AppError.from(CancellationError())

        XCTAssertEqual(appError.code, .inference(.cancelled))
    }

    func testRealtimeCancellationErrorMapsToRealtimeAppError() {
        let appError = AppError.from(CancellationError(), context: .realtimeWebSocket)

        XCTAssertEqual(appError.code, .realtime(.socketNotConnected))
    }
}
