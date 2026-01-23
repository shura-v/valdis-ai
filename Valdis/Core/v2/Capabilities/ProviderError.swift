import Foundation

enum ProviderError: Error, Equatable, Sendable {
    case unsupportedCombination(StorageKind, ConnectionType)
    case capabilityUnavailable(String)
    case operationFailed(String)
    case cancelled
}

extension ProviderError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .unsupportedCombination(storageKind, connectionType):
            return "Unsupported combination: storage=\(storageKind.rawValue), connection=\(connectionType.rawValue)"
        case let .capabilityUnavailable(reason):
            return reason
        case let .operationFailed(reason):
            return reason
        case .cancelled:
            return "Operation cancelled."
        }
    }
}

extension CapabilityError {
    init(providerError: ProviderError) {
        switch providerError {
        case let .capabilityUnavailable(reason):
            self.init(code: .capabilityUnavailable, message: reason)
        case let .operationFailed(reason):
            self.init(code: .unknown, message: reason)
        case let .unsupportedCombination(storageKind, connectionType):
            let message = "Unsupported combination: storage=\(storageKind.rawValue), connection=\(connectionType.rawValue)"
            self.init(code: .capabilityUnavailable, message: message)
        case .cancelled:
            self.init(code: .unknown, message: "Operation cancelled.")
        }
    }
}
