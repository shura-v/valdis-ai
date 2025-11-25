import Foundation

enum ServerBackedMessageFacetError: LocalizedError, Equatable, Sendable {
    case unsupportedAuthority(ConversationAuthority)
    case conversationCreationFailed(id: UUID, message: String)
    case invalidSubmission(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedAuthority(authority):
            return "Unsupported authority: \(authority)"
        case let .conversationCreationFailed(id, message):
            return "Failed to create conversation \(id.uuidString): \(message)"
        case let .invalidSubmission(message):
            return message
        }
    }
}

internal struct RemoteInferenceError: LocalizedError, Sendable {
    internal var message: String
    internal var errorDescription: String? { message }
}
