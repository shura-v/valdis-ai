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

    static func live(
        transportFactory: TransportFactory
    ) -> Self {
        Self { snapshot in
            switch snapshot.connectionType {
            case .serverBacked:
                let transport = try transportFactory.makeTransport(
                    snapshot: snapshot,
                    connectionType: snapshot.connectionType
                )
                return HistorySession(
                    mode: .dedicated,
                    transport: transport
                )
            case .http, .onDevice:
                return HistorySession(mode: .noop)
            }
        }
    }
}
