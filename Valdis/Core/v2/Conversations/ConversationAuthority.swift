import Foundation

/// Describes which side of a provider pairing owns canonical conversation history.
enum ConversationAuthority: Equatable, Sendable {
    /// The local runtime is responsible for conversation storage and command replay.
    case local
    /// The remote runtime persists authoritative conversation state and must echo client identifiers.
    case remote

    /// Indicates whether the provider depends on the remote runtime for history.
    ///
    /// When `true`, the canonical conversation history lives on the server. The
    /// client must hydrate from the backend, subscribe to server events, and
    /// apply a server-wins reconciliation policy so local optimistic mutations
    /// are overwritten by the echoed authoritative events. Providers that
    /// report `false` treat the local store as the source of truth and may skip
    /// remote hydration entirely (or rely on a local echo provider).
    var isServerBacked: Bool {
        switch self {
        case .local:
            return false
        case .remote:
            return true
        }
    }

    /// Signals whether command queueing is required to safely replay offline work.
    ///
    /// When `true`, conversation commands such as `create` and `delete` must
    /// flow through the reliable operation queue. The queue retries offline
    /// work, enforces idempotency by identifier, and releases operations only
    /// after the server echoes the same IDs so reconnects remain safe. When the
    /// value is `false`, providers may persist changes directly to the local
    /// store without enqueueing because the client is authoritative.
    var requiresQueueing: Bool {
        switch self {
        case .local:
            return false
        case .remote:
            return true
        }
    }
}
