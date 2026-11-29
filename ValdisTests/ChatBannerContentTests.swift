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

    func testCopyableErrorTextIncludesCodeAndDetailsFromAppError() {
        let error = AppError(
            code: .inference(.invalidRequest),
            details: .init(["field": "input_schema", "tool_name": "mcp__search"])
        )
        let conversationId = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost:1234/v1",
            apiType: .completions
        )

        let text = ChatConversationStatusIndicator.copyableErrorText(
            displayedText: error.userFacingMessage,
            appError: error,
            fallbackCode: nil,
            conversationId: conversationId,
            conversationState: .error,
            provider: provider
        )

        XCTAssertEqual(
            text,
            """
            \(error.userFacingMessage)
            Code: \(AppErrorCode.inference(.invalidRequest).stableCode)
            Details: field=input_schema tool_name=mcp__search
            Provider: http | completions | http://localhost:1234/v1
            State: error
            Conversation: 11111111-2222-3333-4444-555555555555
            """
        )
    }

    func testCopyableErrorTextFallsBackToStoredAppErrorCode() {
        let text = ChatConversationStatusIndicator.copyableErrorText(
            displayedText: "Request payload is invalid.",
            appError: nil,
            fallbackCode: .inference(.invalidRequest)
        )

        XCTAssertEqual(
            text,
            """
            Request payload is invalid.
            Code: \(AppErrorCode.inference(.invalidRequest).stableCode)
            Source: stored_conversation_state
            """
        )
    }
}
