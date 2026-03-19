import Foundation
import Logging

struct ModelProvisioningRouter {
    private let capability: ModelProvisioning
    private let logUnsupportedCombination: @Sendable (StorageKind, ConnectionType) -> Void

    init(
        capability: ModelProvisioning,
        logUnsupportedCombination: @escaping @Sendable (StorageKind, ConnectionType) -> Void = ModelProvisioningRouter.defaultLog
    ) {
        self.capability = capability
        self.logUnsupportedCombination = logUnsupportedCombination
    }

    func route(
        _ request: ModelProvisioningRequest,
        storageKind: StorageKind,
        connectionType: ConnectionType
    ) throws -> ModelProvisioningHandle {
        switch storageKind {
        case .appSupport:
            return capability.downloadModel(request)
        case .system:
            return capability.ensureModelAvailable(request)
        case .providerLocal:
            return capability.pullModel(request)
        case .bundled, .remote:
            logUnsupportedCombination(storageKind, connectionType)
            throw AppError(
                code: .provider(.misconfigured),
                details: AppErrorDetails([
                    "provider_error": "unsupported_combination",
                    "storage_kind": storageKind.rawValue,
                    "connection_type": connectionType.rawValue
                ])
            )
        }
    }
}

private extension ModelProvisioningRouter {
    static func defaultLog(storageKind: StorageKind, connectionType: ConnectionType) {
        modelProvisioningRouterLogger.warning(
            "Unsupported storage/connection combination. storage=\(storageKind.rawValue) connection=\(connectionType.rawValue)"
        )
    }
}

private let modelProvisioningRouterLogger = Logger(label: "ModelProvisioningRouter")
