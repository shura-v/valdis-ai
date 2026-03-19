import Foundation

extension CapabilitySessionRegistry {
    internal func transportBoundaryAppError(
        for error: Error,
        snapshot: ProviderSnapshot
    ) -> AppError {
        if var appError = error as? AppError {
            if appError.context == nil {
                appError.context = transportBoundaryContext(for: snapshot)
            }
            return appError
        }

        if var appError = (error as? any AppErrorConvertible)?.appError {
            if appError.context == nil {
                appError.context = transportBoundaryContext(for: snapshot)
            }
            return appError
        }

        switch snapshot.connectionType {
        case .serverBacked:
            return AppError.from(error, context: .realtimeWebSocket)
        case .http, .onDevice:
            return AppError.from(error, context: nil)
        }
    }

    internal func transportBoundaryContext(for snapshot: ProviderSnapshot) -> AppErrorContext? {
        switch snapshot.connectionType {
        case .serverBacked:
            return .realtimeWebSocket
        case .http, .onDevice:
            return nil
        }
    }

    internal func rawErrorMessage(from error: Error) -> String {
        if let appError = error as? AppError,
           let description = appError.underlying?.description.trimmingCharacters(in: .whitespacesAndNewlines),
           description.isEmpty == false
        {
            return description
        }

        if let appError = error as? AppError,
           let details = appError.details?.entries
        {
            for key in ["transport_reason", "provider_reason", "reason", "description"] {
                if let value = details[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   value.isEmpty == false
                {
                    return value
                }
            }
        }

        if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           localized.isEmpty == false
        {
            return localized
        }

        let description = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "Connection failed" : description
    }
}
