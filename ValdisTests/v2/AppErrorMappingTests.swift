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

        let payload = appError.realtimePayload(
            extraDetails: [
                "providerKind": ProviderKind.http.rawValue,
                "connectionType": ConnectionType.http.rawValue
            ]
        )

        XCTAssertEqual(payload.message, "Some attached images are corrupted or unsupported. Use different images and try again.")
        XCTAssertEqual(payload.details["app_error_code"], "attachment.corruptImageInput")
        XCTAssertEqual(payload.details["attachment_id"], attachmentID.uuidString)
        XCTAssertEqual(payload.details["image_input_failure"], "encode_failed")
        XCTAssertEqual(payload.details["providerKind"], ProviderKind.http.rawValue)
        XCTAssertEqual(payload.details["connectionType"], ConnectionType.http.rawValue)
    }

    func testAppErrorFromPreservesProviderToolCallParseErrorMetadata() {
        var payloadError = AppError.from(
            NSError(
                domain: "NSCocoaErrorDomain",
                code: 3840,
                userInfo: [NSLocalizedDescriptionKey: "Malformed JSON"]
            )
        )
        payloadError.code = .unknown
        payloadError.details = AppErrorDetails([
            "provider": "openai_compatible",
            "tool_name": NearbyPlacesTool.name,
            "tool_call_id": "call_123"
        ])
        let sourceError = ProviderToolCallParseError(
            appError: payloadError
        )
        let appError = AppError.from(sourceError)

        let payload = appError.realtimePayload(
            extraDetails: [
                "providerKind": ProviderKind.http.rawValue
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

        let payload = appError.realtimePayload(
            extraDetails: [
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
        let appError = AppError(
            code: .provider(.capabilityUnavailable),
            details: AppErrorDetails([
                "provider_error": "capability_unavailable",
                "provider_reason": "provider missing"
            ])
        )

        XCTAssertEqual(appError.code, .provider(.capabilityUnavailable))
        XCTAssertEqual(appError.details?.entries["provider_error"], "capability_unavailable")
        XCTAssertEqual(appError.details?.entries["provider_reason"], "provider missing")
        XCTAssertNil(appError.underlying)
    }

    func testProviderOperationFailedMapsToTypedProviderError() {
        let appError = AppError(
            code: .provider(.operationFailed),
            details: AppErrorDetails([
                "provider_error": "operation_failed",
                "provider_reason": "provider request failed"
            ])
        )

        XCTAssertEqual(appError.code, .provider(.operationFailed))
        XCTAssertEqual(appError.details?.entries["provider_error"], "operation_failed")
        XCTAssertEqual(appError.details?.entries["provider_reason"], "provider request failed")
        XCTAssertNil(appError.underlying)
    }

    func testCancellationErrorMapsToCancelledAppError() {
        let appError = AppError.from(CancellationError())

        XCTAssertEqual(appError.code, .inference(.cancelled))
    }

    func testHTTPStatusCodeMappingReturnsTypedAppErrors() {
        XCTAssertEqual(AppError.fromStatusCode(400).code, .inference(.invalidRequest))
        XCTAssertEqual(AppError.fromStatusCode(401).code, .auth(.unauthorized))
        XCTAssertEqual(AppError.fromStatusCode(403).code, .auth(.forbidden))
        XCTAssertEqual(AppError.fromStatusCode(429).code, .inference(.rateLimited))
        XCTAssertEqual(AppError.fromStatusCode(504).code, .network(.timedOut))
        XCTAssertEqual(AppError.fromStatusCode(500).code, .network(.internalServerError))
    }

    func testRealtimeCancellationErrorMapsToRealtimeAppError() {
        let appError = AppError.from(CancellationError(), context: .realtimeWebSocket)

        XCTAssertEqual(appError.code, .realtime(.socketNotConnected))
    }

    func testUntypedRealtimePayloadMapsToServerErrorWithUnderlyingMessage() {
        let payload = RealtimeErrorPayload(
            message: "Failed to decode event",
            details: [
                "payload_bytes": "128",
                "payload_encoding": "utf8"
            ]
        )

        let appError = AppError.fromUntypedRealtimePayload(payload)

        XCTAssertEqual(appError.code, .realtime(.serverError))
        XCTAssertEqual(appError.context, .realtimeWebSocket)
        XCTAssertEqual(appError.details?.entries["payload_bytes"], "128")
        XCTAssertEqual(appError.underlying?.description, "Failed to decode event")
    }

    func testSwiftCustomStringConvertibleErrorPreservesDescriptionOverGenericNSErrorText() {
        struct SampleTransportError: Error, CustomStringConvertible {
            var description: String { "HTTPClientError.readTimeout" }
        }

        let appError = AppError.from(SampleTransportError())

        XCTAssertEqual(appError.underlying?.description, "HTTPClientError.readTimeout")
    }

    func testAsyncHTTPClientErrorDescriptionMapsToNetworkAppErrorCodes() {
        let timeout = AppError.mapCode(
            from: NSError(domain: "AsyncHTTPClient.HTTPClientError", code: 1),
            description: "HTTPClientError.readTimeout",
            context: nil
        )
        let closed = AppError.mapCode(
            from: NSError(domain: "AsyncHTTPClient.HTTPClientError", code: 1),
            description: "HTTPClientError.remoteConnectionClosed",
            context: nil
        )

        XCTAssertEqual(timeout, .network(.timedOut))
        XCTAssertEqual(closed, .network(.connectionLost))
    }
}
