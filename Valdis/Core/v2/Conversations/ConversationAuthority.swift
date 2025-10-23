import Foundation

/// Describes which side of a provider pairing owns canonical conversation history.
enum ConversationAuthority: Equatable, Sendable {
    /// The client is responsible for conversation storage and command replay.
    case client
    /// The server persists authoritative conversation state and must echo client identifiers.
    case server

    /// Indicates whether the provider depends on the remote runtime for history.
    var isServerBacked: Bool {
        switch self {
        case .client:
            return false
        case .server:
            return true
        }
    }

    /// Signals whether command queueing is required to safely replay offline work.
    var requiresQueueing: Bool {
        switch self {
        case .client:
            return false
        case .server:
            return true
        }
    }
}
