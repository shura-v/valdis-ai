import XCTest
@testable import Valdis

final class ChatBannerContentTests: XCTestCase {
    func testFullStatusPrefersConversationAppErrorCodeSummaryOverStoredMessage() {
        let banner = ChatBannerContent.fullStatus(
            statusMessage: nil,
            errorMessage: nil,
            isStarting: false,
            isStopping: false,
            isPreparingLong: false,
            isRecording: false,
            isAssistantSpeaking: false,
            conversationState: .error,
            conversationErrorMessage: "Provider configuration is invalid.",
            conversationAppErrorCode: .provider(.misconfigured),
            onDismissError: nil
        )

        XCTAssertEqual(banner?.message, AppErrorCode.provider(.misconfigured).summary)
        XCTAssertTrue(banner?.isError == true)
    }

    func testFullStatusFallsBackToConversationAppErrorCodeSummary() {
        let banner = ChatBannerContent.fullStatus(
            statusMessage: nil,
            errorMessage: nil,
            isStarting: false,
            isStopping: false,
            isPreparingLong: false,
            isRecording: false,
            isAssistantSpeaking: false,
            conversationState: .error,
            conversationErrorMessage: nil,
            conversationAppErrorCode: .inference(.streamEndedEarly),
            onDismissError: nil
        )

        XCTAssertEqual(banner?.message, AppErrorCode.inference(.streamEndedEarly).summary)
        XCTAssertTrue(banner?.isError == true)
    }

    func testFullStatusUsesStoredConversationErrorMessageForUnknownAppErrorCode() {
        let banner = ChatBannerContent.fullStatus(
            statusMessage: nil,
            errorMessage: nil,
            isStarting: false,
            isStopping: false,
            isPreparingLong: false,
            isRecording: false,
            isAssistantSpeaking: false,
            conversationState: .error,
            conversationErrorMessage: "Custom migrated failure",
            conversationAppErrorCode: .unknown,
            onDismissError: nil
        )

        XCTAssertEqual(banner?.message, "Custom migrated failure")
        XCTAssertTrue(banner?.isError == true)
    }
}
