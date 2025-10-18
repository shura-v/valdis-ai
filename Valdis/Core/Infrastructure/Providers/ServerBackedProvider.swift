//
//  ServerBackedProvider.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation

/// Lightweight placeholder provider representing the server-backed inference flow on iOS.
///
/// The realtime server owns credential management, model enumeration, and inference execution.
/// Client code should route requests through `ServerBackedInferenceEntryPoint`, which
/// forwards `provider.response.create` payloads over the websocket bridge. This provider
/// simply satisfies the `LLMProvider` protocol so selection lookups succeed without
/// attempting any local inference work.
final class ServerBackedProvider: LLMProvider {
    enum Error: Swift.Error, LocalizedError {
        case unsupportedOperation(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedOperation(let message):
                return message
            }
        }
    }

    private func unsupported(_ operation: String) -> Error {
        .unsupportedOperation("Server-backed provider cannot \(operation); realtime server handles this flow.")
    }

    func probeConnection() async throws {
        let url = await MainActor.run { AppSettings.shared.realtimeWebSocketURL }
        guard let url else { throw RealtimeServerProbe.ProbeError.invalidEndpoint }
        try await RealtimeServerProbe.ping(url: url)
    }

    func listModels() async throws -> [String] {
        throw unsupported("enumerate models locally")
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Swift.Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: unsupported("stream completions locally"))
        }
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {
        // No-op. Server-backed inference is fully orchestrated by the realtime server and
        // `ServerBackedInferenceEntryPoint` on the client. This provider intentionally
        // avoids duplicating that logic locally.
    }
}
