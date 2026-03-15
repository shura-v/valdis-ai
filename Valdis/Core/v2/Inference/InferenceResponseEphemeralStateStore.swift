import Foundation

struct InferenceResponseEphemeralState: Equatable, Sendable {
    struct ActiveToolCall: Equatable, Sendable {
        let toolCallID: UUID
        let toolName: String
        let detail: String?
        let updatedAt: Date
    }

    let conversationID: UUID
    let responseID: UUID
    var accumulatedText: String
    var activeToolCall: ActiveToolCall?

    init(
        conversationID: UUID,
        responseID: UUID,
        accumulatedText: String = "",
        activeToolCall: ActiveToolCall? = nil
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.accumulatedText = accumulatedText
        self.activeToolCall = activeToolCall
    }
}

protocol InferenceResponseEphemeralStateStoring: Sendable {
    func applyTextDelta(_ payload: InferenceTextDeltaEvent) async
    func applyToolCall(_ payload: InferenceToolCallEvent) async
    func clear(responseID: UUID) async
    func snapshot(responseID: UUID) async -> InferenceResponseEphemeralState?
}

actor InferenceResponseEphemeralStateStore: InferenceResponseEphemeralStateStoring {
    private var statesByResponseID: [UUID: InferenceResponseEphemeralState] = [:]

    func applyTextDelta(_ payload: InferenceTextDeltaEvent) async {
        var state = statesByResponseID[payload.responseID] ?? InferenceResponseEphemeralState(
            conversationID: payload.conversationID,
            responseID: payload.responseID
        )
        state.accumulatedText += payload.text
        statesByResponseID[payload.responseID] = state
    }

    func applyToolCall(_ payload: InferenceToolCallEvent) async {
        var state = statesByResponseID[payload.responseID] ?? InferenceResponseEphemeralState(
            conversationID: payload.conversationID,
            responseID: payload.responseID
        )

        switch payload.phase {
        case .started:
            state.activeToolCall = InferenceResponseEphemeralState.ActiveToolCall(
                toolCallID: payload.toolCallID,
                toolName: payload.toolName,
                detail: payload.detail,
                updatedAt: payload.updatedAt
            )
        case .completed, .failed, .cancelled:
            if state.activeToolCall?.toolCallID == payload.toolCallID {
                state.activeToolCall = nil
            }
        }

        statesByResponseID[payload.responseID] = state
    }

    func clear(responseID: UUID) async {
        statesByResponseID.removeValue(forKey: responseID)
    }

    func snapshot(responseID: UUID) async -> InferenceResponseEphemeralState? {
        statesByResponseID[responseID]
    }
}
