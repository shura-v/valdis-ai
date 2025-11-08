import Foundation

struct SessionState: Equatable, Sendable {
    var capability: Capability
    var connectionId: UUID?
    var provider: ProviderSnapshot?
    var phase: SessionPhase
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
    case noop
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
}

enum SessionDisconnectReason: Sendable, Equatable {
    case selectionChanged // пользователь сменил selection → запускаем новый провайдер
    case explicitReset // явный reset по запросу клиента или сервиса
    case idleEviction // реестр погасил сессию по таймауту бездействия
    case networkLost // связь оборвалась извне — провайдер отключился или потерян транспорт
}

extension SessionState {
    var isConnected: Bool {
        provider != nil && phase == .connected
    }
}
