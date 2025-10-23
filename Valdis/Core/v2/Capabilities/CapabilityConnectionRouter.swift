import Foundation
import Logging

struct CapabilityConnectionRouter<Output> {
    private let onDevice: (() throws -> Output)?
    private let http: (() throws -> Output)?
    private let serverBacked: (() throws -> Output)?
    private let logUnsupportedCombination: @Sendable (StorageKind, ConnectionType) -> Void

    init(
        onDevice: (() throws -> Output)? = nil,
        http: (() throws -> Output)? = nil,
        serverBacked: (() throws -> Output)? = nil,
        logUnsupportedCombination: @escaping @Sendable (StorageKind, ConnectionType) -> Void = CapabilityConnectionRouter.defaultLog
    ) {
        self.onDevice = onDevice
        self.http = http
        self.serverBacked = serverBacked
        self.logUnsupportedCombination = logUnsupportedCombination
    }

    func route(
        storageKind: StorageKind,
        connectionType: ConnectionType
    ) throws -> Output {
        switch connectionType {
        case .onDevice:
            if let onDevice {
                return try onDevice()
            }
        case .http:
            if let http {
                return try http()
            }
        case .serverBacked:
            if let serverBacked {
                return try serverBacked()
            }
        }

        logUnsupportedCombination(storageKind, connectionType)
        throw ProviderError.unsupportedCombination(storageKind, connectionType)
    }
}

private extension CapabilityConnectionRouter {
    static func defaultLog(storageKind: StorageKind, connectionType: ConnectionType) {
        capabilityConnectionRouterLogger.warning(
            "Unsupported lifecycle combination. storage=\(storageKind.rawValue) connection=\(connectionType.rawValue)"
        )
    }
}

private let capabilityConnectionRouterLogger = Logger(label: "CapabilityConnectionRouter")
