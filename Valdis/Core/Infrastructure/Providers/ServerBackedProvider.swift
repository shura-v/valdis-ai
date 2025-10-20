//
//  ServerBackedProvider.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation

private enum ServerBackedProviderConstants {
    static let connectionTimeout: TimeInterval = 10
    static let requestTimeout: TimeInterval = 10
}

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
        case missingEndpoint
        case connectionFailed
        case invalidResponse(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedOperation(let message):
                return message
            case .missingEndpoint:
                return "Realtime endpoint is not configured."
            case .connectionFailed:
                return "Unable to connect to the realtime server."
            case .invalidResponse(let message):
                return message
            case .server(let message):
                return message
            }
        }
    }

    private let baseURL: String

    init(baseURL: String = "") {
        self.baseURL = baseURL
    }

    private func unsupported(_ operation: String) -> Error {
        .unsupportedOperation("Server-backed provider cannot \(operation); realtime server handles this flow.")
    }

    func probeConnection() async throws {
        let url = try resolvedRealtimeURL()
        let agent: any RealtimeAgentProtocol = await MainActor.run { RealtimeAgent() }
        defer { Task { @MainActor in agent.disconnect() } }

        await MainActor.run { agent.connect(url: url) }
        guard await agent.waitUntilConnected(timeout: ServerBackedProviderConstants.connectionTimeout) else {
            throw Error.connectionFailed
        }

        let requestId = UUID().uuidString
        let event = ProviderProbeRequestEvent(
            request_id: requestId,
            capability: Capability.llm.rawValue
        )

        let inbound = try await agent.emitWithAck(
            request: event,
            timeout: ServerBackedProviderConstants.requestTimeout,
            match: { ev in
                switch ev {
                case let ok as ProviderProbeResponseEvent:
                    return ok.request_id == requestId
                case let er as ErrorEvent:
                    return er.error.details["request_id"] == requestId
                default:
                    return false
                }
            },
            mapError: { ev in
                if let er = ev as? ErrorEvent, er.error.details["request_id"] == requestId {
                    return Error.server(er.error.humanMessage())
                }
                return nil
            }
        )

        guard let response = inbound as? ProviderProbeResponseEvent, response.ok else {
            throw Error.invalidResponse("Probe did not return a success response.")
        }
    }

    func listModels() async throws -> [String] {
        let url = try resolvedRealtimeURL()
        let agent: any RealtimeAgentProtocol = await MainActor.run { RealtimeAgent() }
        defer { Task { @MainActor in agent.disconnect() } }

        await MainActor.run { agent.connect(url: url) }
        guard await agent.waitUntilConnected(timeout: ServerBackedProviderConstants.connectionTimeout) else {
            throw Error.connectionFailed
        }

        let requestId = UUID().uuidString
        let request = ProviderModelListRequestEvent(request_id: requestId)
        let inbound = try await agent.emitWithAck(
            request: request,
            timeout: ServerBackedProviderConstants.requestTimeout,
            match: { ev in
                switch ev {
                case let ok as ProviderModelListResponseEvent:
                    return ok.request_id == requestId
                case let er as ErrorEvent:
                    return er.error.details["request_id"] == requestId
                default:
                    return false
                }
            },
            mapError: { ev in
                if let er = ev as? ErrorEvent, er.error.details["request_id"] == requestId {
                    return Error.server(er.error.humanMessage())
                }
                return nil
            }
        )

        guard let response = inbound as? ProviderModelListResponseEvent else {
            throw Error.invalidResponse("Realtime server returned unexpected payload for model list.")
        }

        return response.data.map { $0.id }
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

    private func resolvedRealtimeURL() throws -> URL {
        guard baseURL.isEmpty == false else { throw Error.missingEndpoint }
        guard let endpoint = ServerBackedEndpoint(rawValue: baseURL) else {
            throw Error.missingEndpoint
        }
        guard let realtimeURL = endpoint.appendingRealtimePath("/api/v1/realtime") else {
            throw Error.missingEndpoint
        }
        return realtimeURL
    }
}
