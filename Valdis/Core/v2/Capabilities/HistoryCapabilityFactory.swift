import Foundation

struct HistoryCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> HistorySession

    init(make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> HistorySession) {
        self.make = make
    }
}

extension HistoryCapabilityFactory {
    static let unsupported = Self { snapshot in
        throw ProviderError.capabilityUnavailable(
            "No history capability registered for kind \(snapshot.kind.rawValue)"
        )
    }

    static func live() -> Self {
        Self { snapshot in
            let mode: HistorySession.Mode
            switch snapshot.connectionType {
            case .serverBacked:
                mode = .dedicated
            case .http, .onDevice:
                mode = .noop
            }
            return HistorySession(mode: mode)
        }
    }
}
