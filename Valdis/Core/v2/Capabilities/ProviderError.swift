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

extension ProviderError: AppErrorConvertible {
    var appError: AppError {
        switch self {
        case let .capabilityUnavailable(reason):
            return .llmCapabilityUnavailable(reason)
        case let .operationFailed(reason):
            return .llmOperationFailed(reason)
        case let .unsupportedCombination(storageKind, connectionType):
            return AppError(
                code: .provider(.misconfigured),
                context: nil,
                details: AppErrorDetails([
                    "provider_error": "unsupported_combination",
                    "storage_kind": storageKind.rawValue,
                    "connection_type": connectionType.rawValue
                ]),
                underlying: AppErrorUnderlying(
                    domain: "Valdis.ProviderError",
                    code: 2,
                    description: "Unsupported combination: storage=\(storageKind.rawValue), connection=\(connectionType.rawValue)"
                )
            )
        case .cancelled:
            return AppError(code: .unknown)
        }
    }
}
