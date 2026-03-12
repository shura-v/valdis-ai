import Foundation

struct InferenceTextDeltaEvent: Equatable, Sendable {
    let conversationID: UUID
    let responseID: UUID
    let text: String
    let updatedAt: Date
}

enum InferenceToolCallPhase: Equatable, Sendable {
    case started
    case completed
    case failed
    case cancelled
}

struct InferenceToolCallEvent: Equatable, Sendable {
    let conversationID: UUID
    let responseID: UUID
    let toolCallID: UUID
    let providerToolCallID: String
    let toolName: String
    let arguments: JSONValue
    let phase: InferenceToolCallPhase
    let detail: String?
    let updatedAt: Date

    init(
        conversationID: UUID,
        responseID: UUID,
        toolCallID: UUID,
        providerToolCallID: String = "",
        toolName: String,
        arguments: JSONValue = .object([:]),
        phase: InferenceToolCallPhase,
        detail: String? = nil,
        updatedAt: Date
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.toolCallID = toolCallID
        self.providerToolCallID = providerToolCallID
        self.toolName = toolName
        self.arguments = arguments
        self.phase = phase
        self.detail = detail
        self.updatedAt = updatedAt
    }
}

enum InferenceEvent: Equatable, Sendable {
    case textDelta(InferenceTextDeltaEvent)
    case toolCall(InferenceToolCallEvent)
    case completed(
        message: ConversationItemAddedEvent,
        completion: ConversationResponseCompletedEvent
    )
    case failed(ConversationResponseFailedEvent)
    case cancelled(ConversationResponseCancelledEvent)

    init(result: LlmResponseResult) {
        switch result {
        case let .completed(message, completion):
            self = .completed(message: message, completion: completion)
        case let .failed(payload):
            self = .failed(payload)
        case let .cancelled(payload):
            self = .cancelled(payload)
        }
    }

    var terminalResult: LlmResponseResult? {
        switch self {
        case .textDelta, .toolCall:
            return nil
        case let .completed(message, completion):
            return .completed(message: message, completion: completion)
        case let .failed(payload):
            return .failed(payload)
        case let .cancelled(payload):
            return .cancelled(payload)
        }
    }

    var conversationID: UUID {
        switch self {
        case let .textDelta(payload):
            return payload.conversationID
        case let .toolCall(payload):
            return payload.conversationID
        case let .completed(message, _):
            return message.conversationID
        case let .failed(payload):
            return payload.conversationID
        case let .cancelled(payload):
            return payload.conversationID
        }
    }

    var responseID: UUID? {
        switch self {
        case let .textDelta(payload):
            return payload.responseID
        case let .toolCall(payload):
            return payload.responseID
        case let .completed(_, completion):
            return completion.responseID
        case let .failed(payload):
            return payload.responseID
        case let .cancelled(payload):
            return payload.responseID
        }
    }

    var isTerminal: Bool {
        switch self {
        case .textDelta, .toolCall:
            return false
        case .completed, .failed, .cancelled:
            return true
        }
    }
}
