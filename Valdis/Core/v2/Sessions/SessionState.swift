import Foundation

struct SessionState: Equatable, Sendable {
    var capability: Capability
    var connectionId: UUID?
    var provider: ProviderSnapshot?
    var phase: SessionPhase
    var revision: UInt64
    var lastTransitionAt: Date
    var failure: SessionFailure?

    var requiresConnection: Bool { provider?.requiresConnection ?? false }
    var requiresRealtime: Bool { provider?.requiresRealtime ?? false }
    var providerKind: ProviderKind? { provider?.providerKind }
    var conversationAuthority: ConversationAuthority? { provider?.conversationAuthority }
}

enum SessionPhase: String, Equatable, Sendable {
    case idle
    case connecting
    case connected
    case disconnecting
    case failed
}

struct SessionFailure: Equatable, Sendable {
    var reason: SessionDisconnectReason?
    var message: String?
    var occurredAt: Date
}

enum SessionEvent: Equatable, Sendable {
    case stateChanged(SessionState)
    case willDisconnect(capability: Capability, connectionId: UUID, reason: SessionDisconnectReason)
}

enum SessionDisconnectReason: Sendable, Equatable {
    case selectionChanged
    case explicitReset
    case idleEviction
}
