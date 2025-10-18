//
//  ServerBackedProvider.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation

/// Thin adaptor that exposes the server-backed inference flow through the `LLMProvider`
/// interface. The underlying provider is responsible for the actual inference work
/// (e.g. Ollama via the workflow runner); this wrapper simply forwards calls so the
/// rest of the system can treat the server-backed selection as a regular provider.
final class ServerBackedProvider<Wrapped: LLMProvider & InferenceWorkflowProvider>: LLMProvider, InferenceWorkflowProvider {
    private let wrapped: Wrapped

    init(wrapping wrapped: Wrapped) {
        self.wrapped = wrapped
    }

    // MARK: - LLMProvider

    func probeConnection() async throws {
        try await wrapped.probeConnection()
    }

    func listModels() async throws -> [String] {
        try await wrapped.listModels()
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        wrapped.startStreamingCompletion(model: model, promptParts: promptParts)
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {
        await wrapped.handleProviderResponseCreate(event, connectionId: connectionId, context: context)
    }

    // MARK: - InferenceWorkflowProvider

    func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        context: LLMProviderRealtimeContext
    ) async throws -> String {
        try await wrapped.runInference(
            conversationId: conversationId,
            inferenceId: inferenceId,
            model: model,
            params: params,
            context: context
        )
    }

    func failureMessage(for error: Error) -> String {
        wrapped.failureMessage(for: error)
    }
}
