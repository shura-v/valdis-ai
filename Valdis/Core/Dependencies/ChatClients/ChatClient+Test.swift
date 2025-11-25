import ComposableArchitecture
import Dependencies
import Foundation
import XCTestDynamicOverlay

extension ChatClient {
    static let unimplemented = Self(
        setConversationContext: { _, _, _ in
            XCTFail("ChatClient.setConversationContext is unimplemented")
        },
        submit: { _ in
            XCTFail("ChatClient.submit is unimplemented")
            return Task<LlmResponseResult, Error> {
                throw CancellationError()
            }
        },
        resume: { _ in
            XCTFail("ChatClient.resume is unimplemented")
            return Task<LlmResponseResult, Error> {
                throw CancellationError()
            }
        },
        cancelActive: { _ in
            XCTFail("ChatClient.cancelActive is unimplemented")
        },
        requiresConnection: { _ in
            XCTFail("ChatClient.requiresConnection is unimplemented")
            return true
        },
        reset: {
            XCTFail("ChatClient.reset is unimplemented")
        }
    )

    static let testValue = Self(
        setConversationContext: { _, _, _ in },
        submit: { _ in
            Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            }
        },
        resume: { _ in
            Task {
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: UUID(),
                        responseID: UUID(),
                        updatedAt: Date()
                    )
                )
            }
        },
        cancelActive: { _ in },
        requiresConnection: { _ in false },
        reset: {}
    )
}
