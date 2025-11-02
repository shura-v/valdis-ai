import Foundation

struct HistoryCapabilityFactory: Sendable {
    var make: @Sendable (_ descriptor: ProviderDescriptor) async throws -> HistorySession

    init(make: @escaping @Sendable (_ descriptor: ProviderDescriptor) async throws -> HistorySession) {
        self.make = make
    }
}

extension HistoryCapabilityFactory {
    static let unsupported = Self { descriptor in
        throw ProviderError.capabilityUnavailable(
            "No history capability registered for kind \(descriptor.kind.rawValue)"
        )
    }

    static func live() -> Self {
        Self { descriptor in
            let mode: HistorySession.Mode
            switch descriptor.connectionType {
            case .serverBacked:
                mode = .dedicated
            case .http, .onDevice:
                mode = .noop
            }
            return HistorySession(descriptor: descriptor, mode: mode)
        }
    }
}
