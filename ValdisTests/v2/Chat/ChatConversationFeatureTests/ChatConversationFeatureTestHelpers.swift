import ComposableArchitecture
import XCTest

@testable import Valdis

// MARK: - Test Helpers

func cancelledInferenceTask(
    itemsEvent: ConversationItemsCreateEvent
) -> Task<LlmResponseResult, Error> {
    Task {
        let responseID = itemsEvent.create_response?.response_id ?? UUID()
        return .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: itemsEvent.conversation_id,
                responseID: responseID,
                updatedAt: Date()
            )
        )
    }
}

actor SubmitRecorder {
    private var requests: [ServerBackedMessageSubmitRequest] = []

    func record(_ request: ServerBackedMessageSubmitRequest) {
        requests.append(request)
    }

    func all() -> [ServerBackedMessageSubmitRequest] {
        requests
    }
}

actor ResumeRecorder {
    private var requests: [ServerBackedResponseResumeRequest] = []

    func record(_ request: ServerBackedResponseResumeRequest) {
        requests.append(request)
    }

    func all() -> [ServerBackedResponseResumeRequest] {
        requests
    }
}
