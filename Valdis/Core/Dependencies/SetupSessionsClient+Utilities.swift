import Foundation
import Logging

extension SetupSessionsClientImplementation {
    func requireProvider(for capability: Capability) async throws -> ProviderSnapshot {
        guard
            let state = await capabilitySessions.current(capability),
            state.phase == .connected,
            let provider = state.provider
        else {
            throw SetupSessionsError.sessionUnavailable(capability)
        }
        return provider
    }

    func withTimeout<T: Sendable>(
        duration: Duration,
        message: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard duration > .zero else {
            return try await operation()
        }

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }

            group.addTask {
                try await Task.sleep(for: duration)
                throw ProviderError.operationFailed(message)
            }

            guard let result = try await group.next() else {
                throw ProviderError.operationFailed(message)
            }

            group.cancelAll()
            return result
        }
    }

    func metadata(
        provider: ProviderSnapshot,
        requestID: UUID,
        error: Error? = nil
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "providerId": .string(provider.id.uuidString),
            "requestID": .string(requestID.uuidString)
        ]
        if let error {
            metadata["error"] = .string(String(describing: error))
        }
        return metadata
    }
}

actor SessionResultBox<R: Sendable> {
    private var value: R?
    private var error: Error?
    private var invoked = false

    func run(_ operation: @escaping @Sendable () async throws -> R) async {
        invoked = true
        do {
            value = try await operation()
        } catch {
            self.error = error
        }
    }

    func resolve(capability: Capability) throws -> R {
        guard invoked else {
            throw SetupSessionsError.sessionUnavailable(capability)
        }
        if let error {
            throw error
        }
        guard let value else {
            fatalError("Session operation completed without producing a result")
        }
        return value
    }
}
