import Foundation

struct SessionState: Equatable, Sendable {
    var capability: Capability
    var provider: ProviderSnapshot?
    var phase: SessionPhase
    var failure: SessionFailure?
    var inventory: [CapabilityInventoryItem] = []
    var selectedResourceHealth: SttResourceHealth?
    var catalogFailure: AppError?
    var supportedLanguages: [String]?

    var requiresConnection: Bool { provider?.requiresConnection ?? false }
    var requiresPersistentConnection: Bool { provider?.requiresPersistentConnection ?? false }
    var providerKind: ProviderKind? { provider?.providerKind }
    var conversationAuthority: ConversationAuthority? { provider?.conversationAuthority }
}

enum SessionPhase: String, Equatable, Sendable, Hashable {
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
    var appError: AppError?

    var displayMessage: String {
        if let appError {
            return appError.userFacingMessage
        }
        return Self.makeHeadline(from: message)
    }

    static func makeHeadline(
        from raw: String?,
        fallback fallbackMessage: String = "Connection failed"
    ) -> String {
        guard let raw, raw.isEmpty == false else { return fallbackMessage }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return fallbackMessage }
        let delimiters = CharacterSet(charactersIn: ".\n")
        if let range = trimmed.rangeOfCharacter(from: delimiters) {
            let snippet = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if snippet.isEmpty == false {
                return snippet
            }
        }
        return trimmed
    }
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
