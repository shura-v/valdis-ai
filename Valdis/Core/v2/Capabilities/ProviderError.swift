import Foundation

enum ProviderError: Error, Equatable, Sendable {
    case unsupportedCombination(StorageKind, ConnectionType)
    case capabilityUnavailable(String)
    case operationFailed(String)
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
        }
    }
}
