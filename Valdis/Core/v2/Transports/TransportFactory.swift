import Foundation
import Logging

/// Resolves concrete transport adapters for a provider snapshot while keeping the
/// supported strategy matrix in sync with the migration plan.
///
/// - `serverBacked × remote` → WebSocket transport with heartbeats and queue flush.
/// - `serverBacked × onDevice` → WebSocket transport without heartbeats but the same
///   attach → hydrate → flush discipline.
/// - `http × (onDevice | remote)` → Stateless REST executor performing linear retries.
/// - `onDevice × (inApp | onDevice)` → Local executor without reconnects or retries.
struct TransportFactory {
    typealias WebSocketBuilder = @Sendable (_ snapshot: ProviderSnapshot) throws -> any WebSocketConnection
    typealias RestBuilder = @Sendable (_ snapshot: ProviderSnapshot) throws -> any RestConnection
    typealias LocalBuilder = @Sendable (_ snapshot: ProviderSnapshot) throws -> any LocalExecutor

    private let serverBackedRemote: WebSocketBuilder?
    private let serverBackedOnDevice: WebSocketBuilder?
    private let http: RestBuilder?
    private let onDevice: LocalBuilder?
    private let logUnsupportedCombination: @Sendable (StorageKind, ConnectionType) -> Void

    init(
        serverBackedRemote: WebSocketBuilder? = nil,
        serverBackedOnDevice: WebSocketBuilder? = nil,
        http: RestBuilder? = nil,
        onDevice: LocalBuilder? = nil,
        logUnsupportedCombination: @escaping @Sendable (StorageKind, ConnectionType) -> Void = TransportFactory.defaultLog
    ) {
        self.serverBackedRemote = serverBackedRemote
        self.serverBackedOnDevice = serverBackedOnDevice
        self.http = http
        self.onDevice = onDevice
        self.logUnsupportedCombination = logUnsupportedCombination
    }

    func makeTransport(
        snapshot: ProviderSnapshot,
        connectionType: ConnectionType
    ) throws -> any TransportConnection {
        let storageKind = snapshot.storageKind
        switch connectionType {
        case .serverBacked:
            if storageKind.isOnDevice {
                if let serverBackedOnDevice {
                    return try serverBackedOnDevice(snapshot)
                }
                if let serverBackedRemote {
                    return try serverBackedRemote(snapshot)
                }
            } else if let serverBackedRemote {
                return try serverBackedRemote(snapshot)
            }

        case .http:
            if let http {
                return try http(snapshot)
            }

        case .onDevice:
            if let onDevice {
                return try onDevice(snapshot)
            }
        }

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

extension TransportFactory: Sendable {}

private extension TransportFactory {
    static func defaultLog(storageKind: StorageKind, connectionType: ConnectionType) {
        transportFactoryLogger.warning(
            "Unsupported transport combination. storage=\(storageKind.rawValue) connection=\(connectionType.rawValue)"
        )
    }
}

private let transportFactoryLogger = Logger(label: "TransportFactory")
