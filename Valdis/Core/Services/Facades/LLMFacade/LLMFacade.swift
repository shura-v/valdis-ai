//
//  LLMFacade.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//


import Foundation

/// Facade/Router for LLM operations used by view-models.
/// Centralizes provider construction, lightweight caching and error normalization.
protocol LLMFacadeType: Sendable {
    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String)
    func listModels() async throws -> [String]
    func probeConnection() async throws
    func startStreamingCompletion(model: String, promptParts: [String]) async -> (streamId: UUID, stream: AsyncThrowingStream<LLMStreamEvent, Error>)
    func cancel(streamId: UUID) async
    func complete(model: String, promptParts: [String]) async throws -> String
}

/// Thread-safe facade with tiny in-memory cache (to avoid spamming list endpoints during UI updates).
actor LLMFacade: LLMFacadeType {
    let provider: LLMProvider
    private var inflight: [UUID: Task<Void, Never>] = [:]

    init(kind: ProviderKind, baseURL: String, keychainRef: String = "", credentials: String = "") {
        if credentials.isEmpty {
            provider = try! ProviderFactory.makeLLM(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
        } else {
            provider = try! ProviderFactory.makeLLM(kind: kind, baseURL: baseURL, credentials: credentials)
        }
    }

    func listModels() async throws -> [String] {
        return try await provider.listModels()
    }

    func probeConnection() async throws {
        try await provider.probeConnection()
    }

    /// Start a streaming completion for a specific model and prompt parts.
    /// Returns a generated streamId and a stream of events (token/done).
    /// Cancellation is cooperative: we cancel the forwarding Task, which should cancel underlying work if the provider is Task-cooperative.
    func startStreamingCompletion(model: String, promptParts: [String]) async -> (streamId: UUID, stream: AsyncThrowingStream<LLMStreamEvent, Error>) {
        let id = UUID()
        // Delegate to provider for the actual stream source.
        let providerStream = provider.startStreamingCompletion(model: model, promptParts: promptParts)

        let stream = AsyncThrowingStream<LLMStreamEvent, Error> { continuation in
            let t = Task { [weak self] in
                do {
                    for try await ev in providerStream {
                        continuation.yield(ev)
                    }
                    continuation.finish()
                    await self?.untrack(id: id)
                } catch is CancellationError {
                    // Finish gracefully on cancellation
                    continuation.finish()
                    await self?.untrack(id: id)
                } catch {
                    continuation.finish(throwing: error)
                    await self?.untrack(id: id)
                }
            }
            Task { [weak self] in await self?.register(task: t, for: id) }
            continuation.onTermination = { @Sendable _ in
                Task { [weak self] in await self?.cancel(streamId: id) }
            }
        }
        return (id, stream)
    }

    func startStreamingCompletion(model: String, prompt: String) async -> (streamId: UUID, stream: AsyncThrowingStream<LLMStreamEvent, Error>) {
        await startStreamingCompletion(model: model, promptParts: [prompt])
    }

    /// Cancel a stream by its identifier.
    func cancel(streamId: UUID) async {
        inflight[streamId]?.cancel()
        inflight.removeValue(forKey: streamId)
    }

    func complete(model: String, promptParts: [String]) async throws -> String {
        let (streamId, stream) = await startStreamingCompletion(model: model, promptParts: promptParts)
        var aggregated = ""

        do {
            for try await event in stream {
                if Task.isCancelled {
                    throw CancellationError()
                }

                switch event {
                case .token(let token):
                    aggregated.append(token.textChunk)
                case .done:
                    await cancel(streamId: streamId)
                    return aggregated
                }
            }

            await cancel(streamId: streamId)
            return aggregated
        } catch {
            await cancel(streamId: streamId)
            throw error
        }
    }

    // MARK: - Private helpers
    private func register(task: Task<Void, Never>, for id: UUID) {
        inflight[id] = task
    }

    private func untrack(id: UUID) {
        inflight.removeValue(forKey: id)
    }

    
}
