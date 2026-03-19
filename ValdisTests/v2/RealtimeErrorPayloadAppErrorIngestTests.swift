import XCTest

@testable import Valdis

final class RealtimeErrorPayloadAppErrorIngestTests: XCTestCase {
    func testAppErrorCodeRestoresFromStableCode() {
        XCTAssertEqual(AppErrorCode(stableCode: "attachment.corruptImageInput"), .attachment(.corruptImageInput))
        XCTAssertEqual(
            AppErrorCode(stableCode: "attachment.modelDoesNotSupportAttachments"),
            .attachment(.modelDoesNotSupportAttachments)
        )
        XCTAssertEqual(AppErrorCode(stableCode: "realtime.connectionRefused"), .realtime(.connectionRefused))
        XCTAssertEqual(AppErrorCode(stableCode: "tts.voice_not_selected"), .tts(.voiceNotSelected))
        XCTAssertEqual(AppErrorCode(stableCode: "tts.session_unavailable"), .session(.unavailable(.tts)))
        XCTAssertEqual(AppErrorCode(stableCode: "tts.session_not_connected"), .session(.notConnected(.tts)))
        XCTAssertEqual(AppErrorCode(stableCode: "tts.provider_changed"), .session(.providerChanged(.tts)))
        XCTAssertEqual(AppErrorCode(stableCode: "unknown"), .unknown)
        XCTAssertNil(AppErrorCode(stableCode: "attachment.not_existing"))
    }

    func testRealtimeErrorPayloadParsesTypedAppErrorAndPreservesDetails() {
        let payload = RealtimeErrorPayload(
            message: "Some attached images are corrupted or unsupported.",
            details: [
                "app_error_code": "attachment.corruptImageInput",
                "app_error_context": "historySync",
                "attachment_id": "abc"
            ]
        )

        let appError = AppError.from(realtimePayload: payload)

        XCTAssertEqual(appError.code, .attachment(.corruptImageInput))
        XCTAssertEqual(appError.context, .historySync)
        XCTAssertEqual(appError.details?.entries["attachment_id"], "abc")
        XCTAssertEqual(appError.details?.entries["app_error_code"], "attachment.corruptImageInput")
    }

    func testRealtimeErrorPayloadWithoutAppErrorCodeFallsBackToGenericRealtimeAppError() {
        let payload = RealtimeErrorPayload(
            message: "Failed to decode event",
            details: ["request_id": UUID().uuidString]
        )

        let appError = AppError.from(realtimePayload: payload)
        XCTAssertEqual(appError.code, .realtime(.serverError))
        XCTAssertEqual(appError.underlying?.description, "Failed to decode event")
    }
}
